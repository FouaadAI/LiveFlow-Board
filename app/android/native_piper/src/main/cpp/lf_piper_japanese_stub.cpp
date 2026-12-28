// Link stub for piper::JapanesePhonemizer (libpiper references the class
// from piper.cpp, which is compiled into this module).
//
// LiveFlow does NOT bundle OpenJTalk or its system dictionary: the
// dictionary is ~107 MB and upstream libpiper itself treats it as an
// on-demand download, not as bundled app data (see piper.h,
// piper_create_options.openjtalk_dict_dir). Without a dictionary the real
// phonemizer cannot load either — piper.cpp fails piper_create() when
// load() returns false so the caller can fall back. This stub reproduces
// exactly that contract: load() always fails, phonemize() yields nothing.
// Japanese voices are additionally rejected earlier, in lf_piper_load's
// phoneme_type gate, so this code is never exercised at runtime; it only
// satisfies the linker. If an OpenJTalk dictionary pack is ever shipped,
// replace this file with libpiper's japanese_phonemizer.cpp plus the
// open_jtalk build and drop the gate entry.

#include "japanese_phonemizer.h"

namespace piper {

JapanesePhonemizer::JapanesePhonemizer() = default;

JapanesePhonemizer::~JapanesePhonemizer() = default;

bool JapanesePhonemizer::load(const std::string & /*openjtalk_dict_dir*/) {
    return false;
}

std::vector<std::string> JapanesePhonemizer::phonemize(const std::string & /*text*/) {
    return {};
}

std::vector<std::string> JapanesePhonemizer::splitSentences(const std::string & /*text*/) {
    return {};
}

std::string JapanesePhonemizer::phonemizeSentence(const std::string & /*sentence*/) {
    return {};
}

} // namespace piper
