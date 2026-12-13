# Third-party software

## JUCE

ESEC uses the [JUCE framework](https://github.com/juce-framework/JUCE) (version 9.0.7, in `third_party/JUCE` as a
git submodule) for audio device access and AU/VST3 plugin hosting.

JUCE is dual-licensed under the [GNU Affero General Public License v3](https://www.gnu.org/licenses/agpl-3.0.en.html)
and the commercial JUCE licence. ESEC uses it under the AGPLv3. ESEC's own source files are under the MIT License
(see `LICENSE`), which is compatible with the AGPLv3; the ESEC application, which combines them with JUCE, is
distributed under the terms of the AGPLv3. Its complete corresponding source is this repository together with the
JUCE submodule at the commit it points to.

JUCE itself contains further third-party components; their licences are listed in `third_party/JUCE/JUCE.spdx.json`.
