#include "PluginScanning.h"

#include <condition_variable>
#include <deque>
#include <mutex>
#include <csignal>
#include <sys/wait.h>
#include <unistd.h>

using namespace juce;

namespace PluginScanning
{
namespace
{
    constexpr const char* workerUID = "esecscan";

    MemoryBlock toBlock (const XmlElement& xml)
    {
        const auto text = xml.toString (XmlElement::TextFormat().singleLine().withoutHeader());
        return { text.toRawUTF8(), text.getNumBytesAsUTF8() };
    }

    //==========================================================================
    // Worker side: lives in the child process.
    class ScanWorker final : public WorkerHandle,
                             private ChildProcessWorker,
                             private Thread
    {
    public:
        ScanWorker() : Thread ("plugin scan worker")
        {
            addDefaultFormatsToManager (formats);
        }

        ~ScanWorker() override
        {
            signalThreadShouldExit();
            queueChanged.notify_all();
            stopThread (2000);
        }

        bool start (const String& commandLine)
        {
            if (! initialiseFromCommandLine (commandLine, workerUID))
                return false;

            startThread();
            return true;
        }

    private:
        struct Request { String format, identifier; };

        AudioPluginFormatManager formats;
        std::mutex queueLock;
        std::condition_variable queueChanged;
        std::deque<Request> queue;

        void handleConnectionMade() override
        {
            XmlElement ready ("READY");
            ready.setAttribute ("pid", (int) getpid());
            sendMessageToCoordinator (toBlock (ready));
        }

        // The app went away (quit, or killed us on purpose). Plugins loaded here may not shut down cleanly,
        // and the message thread may be stuck inside one, so leave immediately.
        void handleConnectionLost() override    { std::_Exit (0); }

        // Arrives on the IPC thread, which also answers pings, so it must never block: queue it for run().
        void handleMessageFromCoordinator (const MemoryBlock& mb) override
        {
            MemoryInputStream in (mb, false);
            Request r;
            r.format = in.readString();
            r.identifier = in.readString();

            {
                const std::lock_guard<std::mutex> lock (queueLock);
                queue.push_back (r);
            }

            queueChanged.notify_one();
        }

        void run() override
        {
            while (! threadShouldExit())
            {
                // The app died without telling us (crash, force quit): we've been re-parented.
                if (getppid() == 1)
                    std::_Exit (0);

                Request r;

                {
                    std::unique_lock<std::mutex> lock (queueLock);

                    if (! queueChanged.wait_for (lock, std::chrono::milliseconds (500),
                                                 [this] { return ! queue.empty() || threadShouldExit(); }))
                        continue;

                    if (queue.empty())
                        continue;

                    r = queue.front();
                    queue.pop_front();
                }

                sendMessageToCoordinator (toBlock (scan (r)));
            }
        }

        XmlElement scan (const Request& r)
        {
            XmlElement reply ("LIST");
            AudioPluginFormat* format = nullptr;

            for (auto* f : formats.getFormats())
                if (f->getName() == r.format)
                    format = f;

            if (format == nullptr)
            {
                reply.setAttribute ("error", "Unknown plugin format " + r.format);
                return reply;
            }

            OwnedArray<PluginDescription> found;
            String error;

            auto probe = [&]
            {
                try
                {
                    format->findAllTypesForFile (found, r.identifier);
                }
                catch (const std::exception& e)  { error = String ("Threw while loading: ") + e.what(); }
                catch (...)                      { error = "Threw while loading"; }
            };

            PluginDescription desc;
            desc.fileOrIdentifier = r.identifier;
            desc.uniqueId = desc.deprecatedUid = 0;

            if (format->requiresUnblockedMessageThreadDuringCreation (desc))
            {
                // Async AUs: instantiated via the message thread, so probe from here and keep that thread free.
                probe();
            }
            else
            {
                // Everything else on the message thread, where plugins expect to be created.
                WaitableEvent done;
                MessageManager::callAsync ([&] { probe(); done.signal(); });

                while (! done.wait (200))
                    if (threadShouldExit())
                        std::_Exit (0);
            }

            if (error.isNotEmpty())
            {
                reply.setAttribute ("error", error);
                return reply;
            }

            for (auto* d : found)
                reply.addChildElement (d->createXml().release());

            return reply;
        }
    };
}

bool isSkipped (const String& pluginName)
{
    // Matched as whole words, case-insensitive ("Nx" must not match "Onyx"); a digit may follow ("VocAlign6Pro").
    static const StringArray skipWords { "Melodyne", "VocAlign", "Revoice", "RePitch", "ACE Bridge", "ARA",
                                         "SpectraLayers", "Auto-Align", "Nx", "Head Tracker", "Head Panner",
                                         "AUSphericalHeadPanner", "Ambisonics", "Dolby Atmos" };

    const auto name = pluginName.toLowerCase();

    for (auto& word : skipWords)
    {
        const auto w = word.toLowerCase();

        for (int i = name.indexOf (w); i >= 0; i = name.indexOf (i + 1, w))
        {
            const auto end = i + w.length();
            const bool startOk = i == 0 || ! CharacterFunctions::isLetterOrDigit (name[i - 1]);
            const bool endOk   = end >= name.length() || ! CharacterFunctions::isLetter (name[end]);   // "VocAlign6Pro"

            if (startOk && endOk)
                return true;
        }
    }

    return false;
}

bool isWorkerCommandLine (const String& commandLine)
{
    return commandLine.contains (String ("--") + workerUID + ":");
}

std::unique_ptr<WorkerHandle> startWorkerIfRequested (const String& commandLine)
{
    if (! isWorkerCommandLine (commandLine))
        return {};

    Process::setDockIconVisible (false);

    auto worker = std::make_unique<ScanWorker>();

    if (! worker->start (commandLine))
        std::_Exit (1);

    return worker;
}

//==============================================================================
// App side: one running worker process.
class OutOfProcessScanner::Worker final : private ChildProcessCoordinator
{
public:
    explicit Worker (const File& exe)
    {
        launched = launchWorkerProcess (exe, workerUID, 0, 0);
    }

    ~Worker() override
    {
        const auto p = pid.load();
        killWorkerProcess();   // asks it to quit, closes the pipe

        if (p <= 0)
            return;

        // Give it a moment to leave by itself, then make sure (a hung plugin can't stop SIGKILL).
        for (int i = 0; i < 20; ++i)
        {
            if (waitpid (p, nullptr, WNOHANG) == p)
                return;

            Thread::sleep (25);
        }

        ::kill (p, SIGKILL);
        waitpid (p, nullptr, 0);
    }

    enum class State { waiting, gotReply, lost };

    bool waitUntilReady (int ms)
    {
        if (! launched)
            return false;

        std::unique_lock<std::mutex> lock (mutex);
        return changed.wait_for (lock, std::chrono::milliseconds (ms), [this] { return pid > 0 || lost; }) && ! lost;
    }

    bool send (const String& format, const String& identifier)
    {
        MemoryBlock block;
        MemoryOutputStream out (block, false);
        out.writeString (format);
        out.writeString (identifier);
        out.flush();
        return sendMessageToWorker (block);
    }

    State waitForReply (int ms, std::unique_ptr<XmlElement>& replyOut)
    {
        std::unique_lock<std::mutex> lock (mutex);
        changed.wait_for (lock, std::chrono::milliseconds (ms), [this] { return reply != nullptr || lost; });

        if (reply != nullptr)
        {
            replyOut = std::move (reply);
            return State::gotReply;
        }

        return lost ? State::lost : State::waiting;
    }

private:
    bool launched = false;
    std::atomic<int> pid { 0 };
    std::mutex mutex;
    std::condition_variable changed;
    std::unique_ptr<XmlElement> reply;
    bool lost = false;

    void handleMessageFromWorker (const MemoryBlock& mb) override
    {
        auto xml = parseXML (mb.toString());

        if (xml == nullptr)
            return;

        const std::lock_guard<std::mutex> lock (mutex);

        if (xml->hasTagName ("READY"))
            pid = xml->getIntAttribute ("pid");
        else
            reply = std::move (xml);

        changed.notify_all();
    }

    void handleConnectionLost() override
    {
        const std::lock_guard<std::mutex> lock (mutex);
        lost = true;
        changed.notify_all();
    }
};

//==============================================================================
OutOfProcessScanner::OutOfProcessScanner (File workerExecutable, int timeoutPerPluginMs)
    : executable (std::move (workerExecutable)), timeoutMs (timeoutPerPluginMs)
{
}

OutOfProcessScanner::~OutOfProcessScanner() = default;

void OutOfProcessScanner::scanFinished()
{
    worker = nullptr;
}

bool OutOfProcessScanner::findPluginTypesFor (AudioPluginFormat& format, OwnedArray<PluginDescription>& result,
                                              const String& fileOrIdentifier)
{
    // Skip by name without loading it (for AU this reads the registry, for VST3 the bundle name).
    if (isSkipped (format.getNameOfPluginFromIdentifier (fileOrIdentifier)))
        return false;

    if (worker == nullptr && ! workerUnavailable)
    {
        worker = std::make_unique<Worker> (executable);

        if (! worker->waitUntilReady (15000))
        {
            // Couldn't start a worker at all: scan in-process for the rest of this scan, catching what we can.
            DBG ("Plugin scan worker didn't start, scanning in-process");
            worker = nullptr;
            workerUnavailable = true;
        }
    }

    if (workerUnavailable)
    {
        try
        {
            format.findAllTypesForFile (result, fileOrIdentifier);
            return true;
        }
        catch (...)
        {
            result.clear();
            return false;
        }
    }

    if (! worker->send (format.getName(), fileOrIdentifier))
    {
        worker = nullptr;
        return false;
    }

    const auto start = Time::getMillisecondCounter();

    for (;;)
    {
        std::unique_ptr<XmlElement> reply;

        switch (worker->waitForReply (50, reply))
        {
            case Worker::State::gotReply:
            {
                if (reply->hasAttribute ("error"))
                {
                    DBG ("Scan failed for " << fileOrIdentifier << ": " << reply->getStringAttribute ("error"));
                    worker = nullptr;   // it may be in a bad state after a plugin threw
                    return false;
                }

                for (auto* item : reply->getChildIterator())
                {
                    auto d = std::make_unique<PluginDescription>();

                    // Shells (Waves VST3) hold many plugins in one file: drop the skipped ones here.
                    if (d->loadFromXml (*item) && ! isSkipped (d->name))
                        result.add (std::move (d));
                }

                return true;
            }

            case Worker::State::lost:
                DBG ("Plugin crashed the scan worker: " << fileOrIdentifier);
                worker = nullptr;
                return false;

            case Worker::State::waiting:
                break;
        }

        if (shouldExit())   // scan cancelled: don't blame this plugin
        {
            worker = nullptr;
            return true;
        }

        if (Time::getMillisecondCounter() - start > (uint32) timeoutMs)
        {
            DBG ("Plugin hung while scanning: " << fileOrIdentifier);
            worker = nullptr;
            return false;
        }
    }
}
}
