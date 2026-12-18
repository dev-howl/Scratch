#include <juce_audio_utils/juce_audio_utils.h>
#include <juce_gui_extra/juce_gui_extra.h>
#include "Core.h"
#include "Tuner.h"
#include <memory>
#include <optional>
#include <cstring>
#include <cctype>
#include <vector>
using namespace juce;
using namespace scratch;

namespace {
var object() { return var(new DynamicObject()); }
void put(var& v,const char* key,var value){ v.getDynamicObject()->setProperty(Identifier(key),value); }
var get(const var& v,const char* key){return v.getProperty(Identifier(key),{});}
struct Track {
    String id=Uuid().toDashedString(), name="AUDIO";
    int kind=0, colour=0,wave=0;
    float volume=1,pan=0;
    bool mute=false,solo=false,monitor=false;
    std::vector<float> audio,wet;
    int tuneRoot=0,tuneScale=0;double tuneStrength=85;bool tuned=false;
    std::vector<Note> notes;
    var metadata,roll;
};
const char* const scaleNames[]={"Chromatic","Major","Minor","Harmonic minor","Major pentatonic","Minor pentatonic"};
void applyTuning(Track& t){
    t.wet.clear();if(!t.tuned||t.audio.empty())return;
    Tuner tuner(rate);tuner.set(t.tuneRoot,t.tuneScale,t.tuneStrength);
    t.wet.resize(t.audio.size());for(size_t i=0;i<t.audio.size();++i)t.wet[i]=tuner.process(t.audio[i]);
}
struct Session {
    std::vector<Track> tracks;
    int bpm=120,beats=4;
    bool click=false;
    String name="UNTITLED";
};
Colour rgb(unsigned c){return Colour(0xff000000u|c);}
struct Palette {
    bool dark=false;
    Colour ink()const{return rgb(dark?0xf1ebdf:0x231f20);}
    Colour surface()const{return rgb(dark?0x3a3532:0xffffff);}
    Colour background()const{return rgb(dark?0x211e1d:0xffffff);}
    Colour deck()const{return rgb(dark?0x302a27:0xf4ebdb);}
    Colour track(int i)const{static unsigned light[]={0xffe8d6,0xd8f3dc,0xe0eaff,0xfff3b0},night[]={0x4a3426,0x2a4733,0x2e3560,0x4d4724};return rgb((dark?night:light)[i%4]);}
};
struct Look : LookAndFeel_V4 {
    Palette palette;
    void refresh(){setColour(Label::textColourId,palette.ink());setColour(TextEditor::textColourId,palette.ink());setColour(TextEditor::backgroundColourId,palette.surface());setColour(ComboBox::backgroundColourId,palette.surface());setColour(ComboBox::textColourId,palette.ink());setColour(Slider::textBoxTextColourId,palette.ink());}
    void drawButtonBackground(Graphics& g,Button& b,const Colour& colour,bool hover,bool down)override {
        auto r=b.getLocalBounds().toFloat().reduced(1);r.removeFromBottom(4);
        g.setColour(palette.dark?Colours::black:palette.ink());g.fillRoundedRectangle(r.translated(0,4),7);
        if(down)r.translate(0,3);
        auto fill=b.getToggleState()?rgb(0x4ade80):colour;
        g.setColour(hover?fill.brighter(.10f):fill);g.fillRoundedRectangle(r,7);
        g.setColour(palette.ink());g.drawRoundedRectangle(r,7,2.4f);
    }
    void drawButtonText(Graphics& g,TextButton& b,bool,bool)override {
        g.setFont(FontOptions(13,Font::bold)); auto fill=b.findColour(TextButton::buttonColourId);
        auto contrast=b.getToggleState()?rgb(0x231f20):(fill.getPerceivedBrightness()<.47f?Colours::white:rgb(0x231f20));
        g.setColour(contrast.withMultipliedAlpha(b.isEnabled()?1.f:.45f));g.drawFittedText(b.getButtonText(),b.getLocalBounds().reduced(4,5),Justification::centred,1);
    }
};
class Engine : public AudioIODeviceCallback {
public:
    CriticalSection lock;
    Session session;
    AudioDeviceManager devices;
    double deviceRate=rate,pos=0;
    bool playing=false,recording=false,full=false;
    int armed=-1,recordTrack=-1;
    double recordRate=rate;
    size_t written=0;
    std::vector<float> capture;
    std::atomic<float> peak{0};
    int monitorTune=-1;std::unique_ptr<Tuner> live;
    struct Voice {int key=-1,kind=1,wave=0;double age=0;}; std::array<Voice,16> voices{};
    Engine()=default;
    ~Engine()override{devices.removeAudioCallback(this);}
    String initialise(){auto err=devices.initialiseWithDefaultDevices(1,2);if(err.isNotEmpty())err=devices.initialiseWithDefaultDevices(0,2);devices.addAudioCallback(this);return err;}
    size_t length() const {size_t n=0;for(auto& t:session.tracks)n=std::max(n,t.audio.size());return n;}
    double duration() const{return std::max(8.,double(length())/rate);}
    void audioDeviceAboutToStart(AudioIODevice* d)override{const ScopedLock guard(lock);deviceRate=d->getCurrentSampleRate();live=std::make_unique<Tuner>(deviceRate);if(monitorTune>=0&&monitorTune<int(session.tracks.size())){auto& t=session.tracks[size_t(monitorTune)];live->set(t.tuneRoot,t.tuneScale,t.tuneStrength);}}
    void audioDeviceStopped()override{const ScopedLock guard(lock);playing=false;}
    void audioDeviceIOCallbackWithContext(const float* const* in,int ni,float* const* out,int no,int frames,const AudioIODeviceCallbackContext&)override{
        for(int c=0;c<no;++c)if(out[c])FloatVectorOperations::clear(out[c],frames);
        const ScopedTryLock guard(lock);if(!guard.isLocked())return;
        float maxPeak=0;bool solo=false;for(auto& t:session.tracks)solo|=t.solo&&!t.mute;
        const double step=rate/deviceRate; const auto end=length();
        std::array<std::pair<float,float>,128> gains{};
        auto count=std::min(session.tracks.size(),gains.size());
        for(size_t j=0;j<count;++j)gains[j]=scratch::pan(session.tracks[j].pan);
        for(int i=0;i<frames;++i){
            float input=ni>0&&in[0]?in[0][i]:0;maxPeak=std::max(maxPeak,std::abs(input));
            if(recording&&!full){if(written<capture.size())capture[written++]=input;else full=true;}
            float l=0,r=0;float wetInput=monitorTune>=0&&live?live->process(input):input;
            for(size_t j=0;j<count;++j){
                auto& t=session.tracks[j]; if(t.mute||(solo&&!t.solo))continue;
                float s=playing&&(!recording||int(j)!=recordTrack)?scratch::sample(t.tuned&&!t.wet.empty()?t.wet:t.audio,pos):0;
                if(t.monitor&&t.kind==0)s+=(int(j)==monitorTune?wetInput:input)*.65f;
                s*=t.volume;l+=s*gains[j].first;r+=s*gains[j].second;
            }
            for(auto& v:voices)if(v.key>=0){float s=v.kind==2?drum(v.key,v.age):synth(v.key,v.age,.36,v.wave);l+=s*.6f;r+=s*.6f;v.age+=1/deviceRate;if(v.age>.56)v.key=-1;}
            if((playing||recording)&&session.click){auto beat=60./session.bpm;double time=pos/rate;double phase=std::fmod(time,beat);if(phase<.035){float s=float(.18*std::sin(2*pi*((int(time/beat)%session.beats==0)?1400:900)*phase)*std::exp(-phase*125));l+=s;r+=s;}}
            if(no>0&&out[0])out[0][i]=std::clamp(no==1?(l+r)*.5f:l,-1.f,1.f);
            if(no>1&&out[1])out[1][i]=std::clamp(r,-1.f,1.f);
            if(playing||recording)pos+=step;
            if(playing&&!recording&&pos>=end){pos=0;playing=false;}
        }
        peak.store(maxPeak);
    }
    void preview(int key,int kind,int wave){const ScopedLock g(lock);auto it=std::find_if(voices.begin(),voices.end(),[](auto& v){return v.key<0;});if(it==voices.end())it=voices.begin();*it={key,kind,wave,0};}
    bool begin(){
        auto* device=devices.getCurrentAudioDevice();if(!device||device->getActiveInputChannels().isZero())return false;
        if(armed<0||armed>=int(session.tracks.size())||session.tracks[size_t(armed)].kind!=0)return false;
        std::vector<float> buffer(size_t(deviceRate*60*5),0);
        const ScopedLock g(lock);capture.swap(buffer);recordRate=deviceRate;written=0;recordTrack=armed;recording=true;full=false;playing=true;pos=0;return true;
    }
    void finish(){
        std::vector<float> recorded;int index;double sr;
        {const ScopedLock g(lock);if(!recording)return;recording=false;playing=false;pos=0;index=recordTrack;sr=recordRate;capture.swap(recorded);recorded.resize(written);}
        auto mono=resample(recorded,sr);
        const ScopedLock g(lock);if(index>=0&&index<int(session.tracks.size())){auto& t=session.tracks[size_t(index)];t.audio=std::move(mono);t.wet.clear();t.tuned=false;}
    }
};
var encodeRoll(const Track& t,int bpm,int beats){
    var r=t.roll.isObject()?t.roll.clone():object();Array<var> notes;
    for(auto& n:t.notes){auto k=object();put(k,"key",n.key);put(k,"start",n.start);put(k,"length",n.length);put(k,"velocity",n.velocity);if(n.original>=0)put(k,"unquantizedStart",n.original);notes.add(k);}
    put(r,"notes",notes);put(r,"bpm",bpm);
    if(t.kind==2&&!get(r,"kit").isObject()){
        auto kit=object(),pattern=object();Array<var> voices,cells;
        for(int i=0;i<8;++i){auto voice=object();put(voice,"tune",0.);put(voice,"decay",1.);put(voice,"level",.8);voices.add(voice);Array<var> row;for(int j=0;j<16;++j)row.add(0);cells.add(var(row));}
        put(pattern,"cells",cells);put(kit,"name","WINDOWS");put(kit,"voices",voices);put(kit,"pattern",pattern);put(kit,"swing",0.);put(kit,"volume",.8);put(kit,"suggestedBPM",bpm);put(kit,"beatsPerBar",beats);put(r,"kit",kit);
    }
    return r;
}
bool saveArchive(const File& file,const Session& s){
    auto h=object();put(h,"name",s.name);put(h,"bpm",s.bpm);put(h,"beatsPerBar",s.beats);put(h,"click",s.click);Array<var> layers;
    for(auto& t:s.tracks){auto l=t.metadata.isObject()?t.metadata.clone():object();put(l,"id",t.id);put(l,"name",t.name);put(l,"color",t.colour);put(l,"muted",t.mute);put(l,"pan",double(t.pan));put(l,"volume",double(t.volume));put(l,"frames",int(t.audio.size()));put(l,"windowsWave",t.wave);if(t.tuned){auto tuning=object();put(tuning,"root",t.tuneRoot);put(tuning,"scale",String(scaleNames[t.tuneScale]));put(tuning,"sensitivity",t.tuneStrength);put(l,"tuning",tuning);}else l.getDynamicObject()->removeProperty("tuning");if(t.kind)put(l,"roll",encodeRoll(t,s.bpm,s.beats));layers.add(l);}
    put(h,"layers",layers);auto json=JSON::toString(h,true);
    TemporaryFile temp(file);auto stream=temp.getFile().createOutputStream();if(!stream||!stream->openedOk())return false;
    stream->write("NTRK",4);stream->writeByte(1);stream->writeInt(int(json.getNumBytesAsUTF8()));stream->write(json.toRawUTF8(),json.getNumBytesAsUTF8());
    for(auto& t:s.tracks)if(!t.audio.empty())stream->write(t.audio.data(),t.audio.size()*sizeof(float));
    stream->flush();bool ok=stream->getStatus().wasOk();stream.reset();return ok&&temp.overwriteTargetFileWithTemporary();
}
bool loadArchive(const File& file,Session& result){
    auto f=file.createInputStream();if(!f||f->getTotalLength()<9)return false;
    char magic[4]{};if(f->read(magic,4)!=4||std::memcmp(magic,"NTRK",4)!=0||f->readByte()!=1)return false;
    auto size=f->readInt();if(size<=0||size>16*1024*1024||size>f->getNumBytesRemaining())return false;
    MemoryBlock data;f->readIntoMemoryBlock(data,size);auto h=JSON::parse(String::fromUTF8(static_cast<const char*>(data.getData()),size));
    auto layers=get(h,"layers");if(!layers.isArray()||layers.size()>128)return false;
    Session s;s.name=get(h,"name").toString();s.bpm=std::clamp(int(h.getProperty("bpm",120)),40,240);s.click=bool(get(h,"click"));s.beats=int(get(h,"beatsPerBar"))==3?3:4;
    for(int i=0;i<layers.size();++i){
        auto v=layers[i];if(!v.isObject())return false;
        auto frames=int64(get(v,"frames"));if(frames<0||frames>int64(maxFrames)||frames>f->getNumBytesRemaining()/4)return false;
        Track t;t.metadata=v;t.id=get(v,"id").toString();if(t.id.isEmpty())t.id=Uuid().toDashedString();t.name=get(v,"name").toString();t.colour=std::clamp(int(get(v,"color")),0,3);t.mute=bool(get(v,"muted"));t.pan=std::clamp(float(get(v,"pan")),-1.f,1.f);t.volume=std::clamp(float(v.getProperty("volume",1.0)),0.f,2.f);t.wave=std::clamp(int(get(v,"windowsWave")),0,3);
        t.audio.resize(size_t(frames));if(frames&&f->read(t.audio.data(),int(frames*4))!=frames*4)return false;for(auto& a:t.audio)if(!std::isfinite(a))a=0;
        t.roll=get(v,"roll");if(t.roll.isObject()){t.kind=get(t.roll,"kit").isObject()?2:1;auto notes=get(t.roll,"notes");for(int j=0;j<notes.size();++j){auto n=notes[j];Note note{int(get(n,"key")),double(get(n,"start")),double(get(n,"length")),double(get(n,"velocity")),double(n.getProperty("unquantizedStart",-1.))};if(note.key>=0&&note.key<=(t.kind==2?7:127)&&std::isfinite(note.start)&&std::isfinite(note.length)&&note.start>=0&&note.length>0&&note.start<900)t.notes.push_back(note);}}
        auto tuning=get(v,"tuning");if(tuning.isObject()){t.tuned=true;t.tuneRoot=std::clamp(int(get(tuning,"root")),0,11);t.tuneStrength=std::clamp(double(get(tuning,"sensitivity")),0.,100.);for(int k=0;k<6;++k)if(get(tuning,"scale").toString()==scaleNames[k])t.tuneScale=k;applyTuning(t);}
        s.tracks.push_back(std::move(t));
    }
    if(f->getNumBytesRemaining()!=0)return false;result=std::move(s);return true;
}

class MainView : public Component,private Timer,public FileDragAndDropTarget {
    Engine engine;Look look;AudioFormatManager formats;
    Label project,status,clock;TextButton add{" + ADD TRACK"},import{"IMPORT"},open{"OPEN"},save{"SAVE"},exportBtn{"EXPORT WAV"},settings{"SETTINGS"},theme{"DARK"},tune{"AUTO TUNE"},rewind{"|<<"},play{"PLAY"},rec{"REC"},synthBtn{"SYNTH"},drumsBtn{"DRUMS"},undo{"UNDO"},click{"CLICK"},quant{"QUANTIZE"},revert{"REVERT"};
    ComboBox bpm,metre,gridBox,wave;
    Viewport viewport;Component laneList;std::unique_ptr<FileChooser> chooser;
    File current;int editor=-1;std::optional<Session> previous;
    std::vector<std::unique_ptr<Component>> rows;
    Rectangle<int> editBounds,transport;
    int activeNote=-1; bool dragResize=false;double dragOffset=0;
    static constexpr int rowHeight=105;
    void msg(String s){status.setText(s,dontSendNotification);}
    void button(TextButton& b,std::function<void()> fn){addAndMakeVisible(b);b.onClick=std::move(fn);b.setWantsKeyboardFocus(false);}
    void colours(){
        look.refresh();auto p=look.palette;
        for(auto* b:{&add,&import,&open,&settings,&theme,&rewind,&play,&synthBtn,&drumsBtn,&tune,&undo,&click,&quant,&revert})b->setColour(TextButton::buttonColourId,p.surface());
        for(auto* b:{&save,&exportBtn})b->setColour(TextButton::buttonColourId,rgb(0x3b82f6));
        rec.setColour(TextButton::buttonColourId,rgb(0xff4d4d));project.setColour(Label::textColourId,p.ink());status.setColour(Label::textColourId,p.ink());clock.setColour(Label::textColourId,rgb(0x4ade80));rebuild();repaint();
    }
    bool editingAllowed(){if(engine.recording){msg("Stop recording before editing.");return false;}return true;}
    void checkpoint(){const ScopedLock g(engine.lock);previous=engine.session;}
    void stop(){engine.finish();{const ScopedLock g(engine.lock);engine.playing=false;}rebuild();}
    void togglePlay(){if(engine.recording){stop();return;}const ScopedLock g(engine.lock);if(engine.length()==0){msg("Add or record audio first.");return;}engine.playing=!engine.playing;}
    void toggleRec(){if(engine.recording){stop();msg("Take recorded");return;}if(engine.armed<0){addTrack(0);}checkpoint();if(!engine.begin())msg("Arm an audio track and enable a microphone in Settings.");else msg("Recording • press R or Space to stop");}
    void addTrack(int kind){if(!editingAllowed())return;if(engine.session.tracks.size()>=128){msg("Track limit reached");return;}checkpoint();{const ScopedLock g(engine.lock);Track t;t.kind=kind;t.name=kind==1?"SYNTH":kind==2?"DRUMS":"AUDIO";t.colour=int(engine.session.tracks.size()%4);engine.session.tracks.push_back(std::move(t));engine.armed=int(engine.session.tracks.size())-1;editor=kind?engine.armed:-1;}rebuild();viewport.setViewPosition(0,laneList.getHeight());}
    void chooseTrack(){PopupMenu m;m.addItem(1,"Audio");m.addItem(2,"Synth");m.addItem(3,"Drums");m.showMenuAsync(PopupMenu::Options().withTargetComponent(&add),[safe=Component::SafePointer<MainView>(this)](int id){if(safe&&id)safe->addTrack(id-1);});}
    void showEditor(int i){if(!editingAllowed())return;editor=editor==i?-1:i;activeNote=-1;resized();repaint();}
    void instrument(int kind){if(!editingAllowed())return;int i=engine.armed;if(i>=0&&engine.session.tracks[size_t(i)].kind==kind)showEditor(i);else addTrack(kind);}
    void rerender(int i){if(i<0||i>=int(engine.session.tracks.size()))return;auto& t=engine.session.tracks[size_t(i)];auto audio=scratch::render(t.notes,t.kind==2,t.wave);{const ScopedLock g(engine.lock);t.audio=std::move(audio);}repaint();for(auto& row:rows)row->repaint();}
    void tuningMenu(){
        if(!editingAllowed())return;int i=engine.armed;if(i<0||engine.session.tracks[size_t(i)].kind!=0){msg("Arm an audio track to use Auto Tune.");return;}
        auto& t=engine.session.tracks[size_t(i)];PopupMenu menu,roots,scales,strength;
        StringArray names{"C","C#","D","D#","E","F","F#","G","G#","A","A#","B"};
        for(int j=0;j<12;++j)roots.addItem(100+j,names[j],true,t.tuneRoot==j);
        for(int j=0;j<6;++j)scales.addItem(200+j,scaleNames[j],true,t.tuneScale==j);
        for(int j:{25,50,75,85,100})strength.addItem(300+j,String(j)+"%",true,t.tuneStrength==j);
        menu.addItem(1,"Correct recorded take",!t.audio.empty(),t.tuned);menu.addItem(2,"Correct monitored input",t.monitor,engine.monitorTune==i);menu.addSubMenu("Key",roots);menu.addSubMenu("Scale",scales);menu.addSubMenu("Sensitivity",strength);
        menu.showMenuAsync(PopupMenu::Options().withTargetComponent(&tune),[safe=Component::SafePointer<MainView>(this),i](int id){
            if(!safe||!id||!safe->editingAllowed()||i>=int(safe->engine.session.tracks.size()))return;
            safe->checkpoint();auto& engine=safe->engine;auto& track=engine.session.tracks[size_t(i)];
            // Build the corrected take outside the callback lock, then swap atomically.
            Track changed=track;
            if(id==1)changed.tuned=!changed.tuned;
            else if(id>=100&&id<112)changed.tuneRoot=id-100;
            else if(id>=200&&id<206)changed.tuneScale=id-200;
            else if(id>=325&&id<=400)changed.tuneStrength=id-300;
            applyTuning(changed);
            auto live=std::make_unique<Tuner>(engine.deviceRate);live->set(changed.tuneRoot,changed.tuneScale,changed.tuneStrength);
            {const ScopedLock guard(engine.lock);track.tuned=changed.tuned;track.tuneRoot=changed.tuneRoot;track.tuneScale=changed.tuneScale;track.tuneStrength=changed.tuneStrength;track.wet.swap(changed.wet);
            if(id==2)engine.monitorTune=engine.monitorTune==i?-1:i;if(engine.monitorTune==i)engine.live=std::move(live);}
            safe->msg("Auto Tune: "+track.name+" / "+String(scaleNames[track.tuneScale]));
        });
    }
    void quantizeAll(bool restore){if(editor<0||!editingAllowed())return;checkpoint();auto& t=engine.session.tracks[size_t(editor)];for(auto& n:t.notes)scratch::quantize(n,restore?-1:gridBox.getSelectedId()-1,engine.session.bpm);rerender(editor);}
    void pick(String title,String filter,int flags,std::function<void(File)> done,File start={}){
        chooser=std::make_unique<FileChooser>(title,start,filter);chooser->launchAsync(flags,[safe=Component::SafePointer<MainView>(this),done=std::move(done)](const FileChooser& c){if(safe&&c.getResult()!=File{})done(c.getResult());});
    }
    void saveProject(){if(!editingAllowed())return;auto commit=[this](File f){f=f.withFileExtension("scratch");engine.session.name=project.getText();if(saveArchive(f,engine.session)){current=f;msg("Saved "+f.getFileName());}else msg("Could not save project");};if(current!=File{})commit(current);else pick("Save project","*.scratch",FileBrowserComponent::saveMode|FileBrowserComponent::canSelectFiles|FileBrowserComponent::warnAboutOverwriting,commit,File::getSpecialLocation(File::userDocumentsDirectory).getChildFile(project.getText()+".scratch"));}
    void openProject(File f){if(!editingAllowed())return;Session s;if(!loadArchive(f,s)){msg("Invalid or unsupported Scratch project");return;}checkpoint();{const ScopedLock g(engine.lock);engine.playing=false;engine.pos=0;engine.session=std::move(s);engine.monitorTune=-1;engine.armed=engine.session.tracks.empty()?-1:0;}editor=-1;current=f;sync();rebuild();msg("Opened "+f.getFileName());}
    void loadAudio(File f){
        if(!editingAllowed())return;if(f.hasFileExtension("scratch")){openProject(f);return;}if(engine.session.tracks.size()>=128)return;
        std::unique_ptr<AudioFormatReader> reader(formats.createReaderFor(f));if(!reader||reader->lengthInSamples<=0||reader->sampleRate<=0||reader->lengthInSamples/reader->sampleRate>900||reader->lengthInSamples>100000000){msg("Unsupported audio (max 15 minutes)");return;}
        AudioBuffer<float> buffer(int(std::min(2u,reader->numChannels)),int(reader->lengthInSamples));if(!reader->read(&buffer,0,buffer.getNumSamples(),0,true,true)){msg("Audio decoding failed");return;}
        std::vector<float> mono(size_t(buffer.getNumSamples()));for(int i=0;i<buffer.getNumSamples();++i)mono[size_t(i)]=buffer.getNumChannels()==2?.5f*(buffer.getSample(0,i)+buffer.getSample(1,i)):buffer.getSample(0,i);
        Track t;t.name=f.getFileNameWithoutExtension();t.audio=resample(mono,reader->sampleRate);t.colour=int(engine.session.tracks.size()%4);checkpoint();{const ScopedLock g(engine.lock);engine.session.tracks.push_back(std::move(t));engine.armed=int(engine.session.tracks.size())-1;}rebuild();msg("Imported "+f.getFileName());
    }
    bool writeWave(File f,const Session& s,int stem,size_t length){
        TemporaryFile tmp(f);auto out=tmp.getFile().createOutputStream();if(!out||!out->openedOk())return false;
        out->write("RIFF",4);out->writeInt(int(36+length*6));out->write("WAVEfmt ",8);out->writeInt(16);out->writeShort(1);out->writeShort(2);out->writeInt(48000);out->writeInt(288000);out->writeShort(6);out->writeShort(24);out->write("data",4);out->writeInt(int(length*6));
        std::vector<std::pair<float,float>> gains;for(auto& t:s.tracks)gains.push_back(scratch::pan(t.pan));
        for(size_t base=0;base<length;base+=4096){MemoryBlock block(std::min(size_t(4096),length-base)*6);auto* bytes=static_cast<uint8_t*>(block.getData());for(size_t i=base;i<std::min(base+4096,length);++i){float l=0,r=0;for(size_t j=0;j<s.tracks.size();++j){auto& t=s.tracks[j];if(t.mute||(stem>=0&&int(j)!=stem)||i>=t.audio.size())continue;auto v=(t.tuned&&!t.wet.empty()?t.wet[i]:t.audio[i])*t.volume;l+=v*gains[j].first;r+=v*gains[j].second;}for(float x:{l,r}){int32_t q=int32_t(std::round(std::clamp(x,-1.f,1.f)*8388607));*bytes++=uint8_t(q);*bytes++=uint8_t(q>>8);*bytes++=uint8_t(q>>16);}}out->write(block.getData(),block.getSize());}
        out->flush();bool ok=out->getStatus().wasOk();out.reset();return ok&&tmp.overwriteTargetFileWithTemporary();
    }
    void exportAudio(){if(!editingAllowed())return;auto n=engine.length();if(!n){msg("No audio to export");return;}pick("Choose export folder","*",FileBrowserComponent::openMode|FileBrowserComponent::canSelectDirectories,[this](File dir){if(!editingAllowed())return;auto n=engine.length();if(!n)return;auto s=engine.session;auto folder=dir.getNonexistentChildFile(File::createLegalFileName(s.name)+" - Stems","",false);if(!folder.createDirectory().wasOk()){msg("Could not create export directory");return;}bool ok=writeWave(folder.getChildFile("Mix.wav"),s,-1,n);for(size_t i=0;i<s.tracks.size();++i)if(!s.tracks[i].mute&&!s.tracks[i].audio.empty())ok=writeWave(folder.getChildFile(String(int(i+1))+" - "+File::createLegalFileName(s.tracks[i].name)+".wav"),s,int(i),n)&&ok;msg(ok?"Exported mix and stems to "+folder.getFileName():"Some exports failed");});}
    void sync(){project.setText(engine.session.name,dontSendNotification);bpm.setSelectedId(engine.session.bpm,dontSendNotification);metre.setSelectedId(engine.session.beats,dontSendNotification);click.setToggleState(engine.session.click,dontSendNotification);}
    class Lane : public Component {
        MainView& owner;int index;
        Label name;TextButton arm{"R"},monitor{"I"},mute{"M"},solo{"S"},edit{"ROLL"},remove{"X"};Slider vol,pan;
        Rectangle<int> waveform;
        Track& track(){return owner.engine.session.tracks[size_t(index)];}
    public:
        Lane(MainView& v,int i):owner(v),index(i){
            auto& t=track();name.setText(t.name,dontSendNotification);name.setEditable(true);addAndMakeVisible(name);name.onTextChange=[this]{if(!owner.editingAllowed())return;const ScopedLock g(owner.engine.lock);track().name=name.getText();};
            auto bind=[&](TextButton& b,bool toggle,std::function<void()> cb){addAndMakeVisible(b);b.setWantsKeyboardFocus(false);b.setClickingTogglesState(toggle);b.setColour(TextButton::buttonColourId,owner.look.palette.surface());b.onClick=std::move(cb);};
            bind(arm,false,[this]{if(!owner.editingAllowed())return;{const ScopedLock g(owner.engine.lock);owner.engine.armed=owner.engine.armed==index?-1:index;}owner.repaint();for(auto& r:owner.rows)r->repaint();});
            bind(monitor,true,[this]{const ScopedLock g(owner.engine.lock);track().monitor=monitor.getToggleState();});
            bind(mute,true,[this]{const ScopedLock g(owner.engine.lock);track().mute=mute.getToggleState();});
            bind(solo,true,[this]{const ScopedLock g(owner.engine.lock);track().solo=solo.getToggleState();});
            bind(edit,false,[this]{owner.showEditor(index);});
            bind(remove,false,[this]{if(!owner.editingAllowed())return;MessageManager::callAsync([safe=Component::SafePointer<MainView>(&owner),i=index]{if(safe)safe->removeTrack(i);});});
            monitor.setVisible(t.kind==0);edit.setVisible(t.kind!=0);monitor.setToggleState(t.monitor,dontSendNotification);mute.setToggleState(t.mute,dontSendNotification);solo.setToggleState(t.solo,dontSendNotification);
            for(auto* s:{&vol,&pan}){addAndMakeVisible(*s);s->setSliderStyle(Slider::RotaryHorizontalVerticalDrag);s->setTextBoxStyle(Slider::TextBoxBelow,false,45,17);s->setColour(Slider::rotarySliderFillColourId,rgb(0x3b82f6));s->setWantsKeyboardFocus(false);}
            vol.setRange(0,2,.01);vol.setValue(t.volume,dontSendNotification);vol.onValueChange=[this]{const ScopedLock g(owner.engine.lock);track().volume=float(vol.getValue());};
            pan.setRange(-1,1,.01);pan.setValue(t.pan,dontSendNotification);pan.onValueChange=[this]{const ScopedLock g(owner.engine.lock);track().pan=float(pan.getValue());};
            vol.setTooltip("Track volume");pan.setTooltip("Stereo pan");arm.setTooltip("Arm for recording");monitor.setTooltip("Input monitoring (use headphones)");mute.setTooltip("Mute track");solo.setTooltip("Solo track");remove.setTooltip("Delete track");
        }
        void resized()override{
            auto r=getLocalBounds().reduced(12);auto left=r.removeFromLeft(145);name.setBounds(left.removeFromTop(31));auto buttons=left.removeFromBottom(30);arm.setBounds(buttons.removeFromLeft(33));monitor.setBounds(buttons.removeFromLeft(33));edit.setBounds(buttons.removeFromLeft(58));
            r.removeFromLeft(10);auto controls=r.removeFromRight(190);auto top=controls.removeFromTop(30);mute.setBounds(top.removeFromLeft(38));solo.setBounds(top.removeFromLeft(38));remove.setBounds(top.removeFromRight(38));vol.setBounds(controls.removeFromLeft(72));pan.setBounds(controls.removeFromLeft(72));waveform=r.reduced(7,7);
        }
        void paint(Graphics& g)override{
            auto p=owner.look.palette;auto r=getLocalBounds().toFloat().reduced(3);r.removeFromBottom(4);g.setColour(p.dark?Colours::black:p.ink());g.fillRoundedRectangle(r.translated(2,4),11);g.setColour(p.track(track().colour));g.fillRoundedRectangle(r,11);g.setColour(p.ink());g.drawRoundedRectangle(r,11,2.5);
            auto& t=track();g.setFont(FontOptions(11,Font::bold));g.drawText(t.kind==0?"AUDIO":t.kind==1?"SYNTH":"DRUMS",16,32,115,18,Justification::centredLeft);g.drawText("VOL                 PAN",getWidth()-194,34,170,15,Justification::centredLeft);
            arm.setToggleState(owner.engine.armed==index,dontSendNotification);g.setColour(p.surface());g.fillRoundedRectangle(waveform.toFloat(),7);g.setColour(p.ink());g.drawRoundedRectangle(waveform.toFloat(),7,1.8);
            static unsigned bars[]={0xff9f1c,0x2ec4b6,0x5e60ce,0xf4a261};auto d=owner.engine.duration();auto y=waveform.getCentreY();g.setColour(p.ink().withAlpha(.15f));g.drawHorizontalLine(y,float(waveform.getX()+3),float(waveform.getRight()-3));g.setColour(rgb(bars[t.colour]));
            auto width=std::max(1,waveform.getWidth()-6);for(int x=0;x<width;x+=3){auto begin=size_t(x*d*rate/width);if(begin>=t.audio.size())break;auto end=std::min(t.audio.size(),size_t((x+3)*d*rate/width));float peak=0;for(size_t i=begin;i<end;i+=std::max(size_t(1),(end-begin)/32))peak=std::max(peak,std::abs(t.audio[i]));auto h=std::min(1.f,peak)*float(waveform.getHeight()-8)*.5f;g.fillRect(float(waveform.getX()+3+x),float(y)-h,2.f,std::max(1.f,2*h));}
            double pos;{const ScopedLock lock(owner.engine.lock);pos=owner.engine.pos/rate;}g.setColour(rgb(0xff4d4d));g.fillRect(float(waveform.getX()+3+std::clamp(pos/d,0.,1.)*width),float(waveform.getY()+3),2.f,float(waveform.getHeight()-6));
        }
        void mouseDown(const MouseEvent& e)override{if(waveform.contains(e.getPosition())&&!owner.engine.recording){const ScopedLock g(owner.engine.lock);owner.engine.pos=std::clamp(double(e.x-waveform.getX())/std::max(1,waveform.getWidth()),0.,1.)*owner.engine.duration()*rate;}}
    };
    void removeTrack(int i){if(!editingAllowed()||i<0||i>=int(engine.session.tracks.size()))return;checkpoint();{const ScopedLock g(engine.lock);engine.monitorTune=-1;engine.session.tracks.erase(engine.session.tracks.begin()+i);engine.armed=engine.session.tracks.empty()?-1:std::min(i,int(engine.session.tracks.size()-1));}editor=-1;rebuild();}
    void rebuild(){rows.clear();for(int i=0;i<int(engine.session.tracks.size());++i){auto row=std::make_unique<Lane>(*this,i);laneList.addAndMakeVisible(*row);rows.push_back(std::move(row));}resized();repaint();}
    void undoChange(){if(!editingAllowed()||!previous)return;{const ScopedLock g(engine.lock);engine.playing=false;engine.pos=0;std::swap(engine.session,*previous);engine.monitorTune=-1;engine.armed=engine.session.tracks.empty()?-1:0;}editor=-1;sync();rebuild();msg("Undo / redo");}
    Rectangle<int> gridRect()const{return editBounds.reduced(12).withTrimmedTop(38).withTrimmedLeft(77);}
    int rollRows()const{return editor>=0&&engine.session.tracks[size_t(editor)].kind==2?8:24;}
    double rollDuration()const{return std::max(60./engine.session.bpm*engine.session.beats*2,engine.duration());}
    int keyAt(int y)const{auto g=gridRect();auto row=std::clamp((y-g.getY())*rollRows()/std::max(1,g.getHeight()),0,rollRows()-1);return rollRows()==8?row:83-row;}
    int rowAt(int key)const{return rollRows()==8?key:83-key;}
    double timeAt(int x)const{auto g=gridRect();return std::clamp(double(x-g.getX())/std::max(1,g.getWidth()),0.,.9999)*rollDuration();}
    Rectangle<float> noteRect(const Note& n)const{auto gr=gridRect().toFloat();float rh=gr.getHeight()/rollRows();return {gr.getX()+float(n.start/rollDuration())*gr.getWidth(),gr.getY()+rowAt(n.key)*rh+1,std::max(4.f,float(n.length/rollDuration())*gr.getWidth()),std::max(2.f,rh-2)};}
    void drawRoll(Graphics& g){
        if(editor<0)return;auto& t=engine.session.tracks[size_t(editor)];auto p=look.palette;g.setColour(p.deck());g.fillRect(editBounds);g.setColour(p.ink());g.drawRect(editBounds,2);g.setFont(FontOptions(14,Font::bold));g.drawText(t.name+" / NOTE EDITOR",editBounds.getX()+15,editBounds.getY()+5,250,27,Justification::centredLeft);
        auto gr=gridRect();g.setColour(p.surface());g.fillRect(gr);auto rh=float(gr.getHeight())/rollRows();const char* drums[]={"KICK","SNARE","CLAP","HAT","OPEN HAT","TOM LOW","TOM HIGH","CRASH"};
        const char* names[]={"C","C#","D","D#","E","F","F#","G","G#","A","A#","B"};
        g.setFont(FontOptions(10));for(int j=0;j<rollRows();++j){float y=gr.getY()+j*rh;int key=83-j;String label=t.kind==2?String(drums[j]):String(names[key%12])+String(key/12-1);g.setColour(p.ink());g.drawText(label,gr.getX()-74,int(y),69,int(rh),Justification::centredRight);g.setColour(p.ink().withAlpha(.19f));g.drawHorizontalLine(int(y),float(gr.getX()),float(gr.getRight()));}
        auto dur=rollDuration();auto step=scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm);for(double s=0;s<dur;s+=step){float x=gr.getX()+float(s/dur)*gr.getWidth();g.setColour(p.ink().withAlpha(.18f));g.drawVerticalLine(int(x),float(gr.getY()),float(gr.getBottom()));}
        Graphics::ScopedSaveState clip(g);g.reduceClipRegion(gr);
        for(size_t i=0;i<t.notes.size();++i){auto& n=t.notes[i];if(rowAt(n.key)<0||rowAt(n.key)>=rollRows())continue;g.setColour(int(i)==activeNote?rgb(0xffd166):rgb(0x3b82f6));g.fillRoundedRectangle(noteRect(n),3);g.setColour(p.ink());g.drawRoundedRectangle(noteRect(n),3,1);}
    }
public:
    MainView(){
        setLookAndFeel(&look);setWantsKeyboardFocus(true);formats.registerBasicFormats();
        addAndMakeVisible(project);project.setEditable(true);project.setFont(FontOptions(20,Font::bold));project.onTextChange=[this]{engine.session.name=project.getText();};
        addAndMakeVisible(status);status.setFont(FontOptions(12));addAndMakeVisible(clock);clock.setFont(FontOptions(29,Font::bold));clock.setJustificationType(Justification::centred);
        button(add,[this]{chooseTrack();});button(import,[this]{pick("Import audio","*.wav;*.mp3;*.aiff;*.flac;*.ogg",FileBrowserComponent::openMode|FileBrowserComponent::canSelectFiles,[this](File f){loadAudio(f);});});
        button(open,[this]{pick("Open Scratch project","*.scratch",FileBrowserComponent::openMode|FileBrowserComponent::canSelectFiles,[this](File f){openProject(f);});});
        button(save,[this]{saveProject();});button(exportBtn,[this]{exportAudio();});
        button(settings,[this]{if(!editingAllowed())return;DialogWindow::LaunchOptions o;o.dialogTitle="Audio settings";o.dialogBackgroundColour=look.palette.background();auto* selector=new AudioDeviceSelectorComponent(engine.devices,0,2,1,2,true,true,true,false);selector->setSize(550,400);o.content.setOwned(selector);o.useNativeTitleBar=true;o.resizable=true;o.launchAsync();});
        button(theme,[this]{look.palette.dark=!look.palette.dark;theme.setButtonText(look.palette.dark?"LIGHT":"DARK");colours();});
        button(rewind,[this]{if(!engine.recording){const ScopedLock g(engine.lock);engine.pos=0;}});button(play,[this]{togglePlay();});button(rec,[this]{toggleRec();});button(synthBtn,[this]{instrument(1);});button(drumsBtn,[this]{instrument(2);});button(tune,[this]{tuningMenu();});button(undo,[this]{undoChange();});
        button(click,[this]{const ScopedLock g(engine.lock);engine.session.click=click.getToggleState();});click.setClickingTogglesState(true);button(quant,[this]{quantizeAll(false);});button(revert,[this]{quantizeAll(true);});
        addAndMakeVisible(bpm);for(int n=40;n<=240;++n)bpm.addItem(String(n)+" BPM",n);bpm.onChange=[this]{const ScopedLock g(engine.lock);engine.session.bpm=bpm.getSelectedId();repaint();};
        addAndMakeVisible(metre);metre.addItem("3/4",3);metre.addItem("4/4",4);metre.onChange=[this]{const ScopedLock g(engine.lock);engine.session.beats=metre.getSelectedId();repaint();};
        addAndMakeVisible(gridBox);StringArray grids{"1/4","1/8","1/16","1/32","1/4T","1/8T","1/16T"};gridBox.addItemList(grids,1);gridBox.setSelectedId(3);gridBox.onChange=[this]{repaint();};
        addAndMakeVisible(wave);wave.addItemList({"SINE","SAW","SQUARE","TRIANGLE"},1);wave.setSelectedId(1);wave.onChange=[this]{if(editor>=0&&engine.session.tracks[size_t(editor)].kind==1){checkpoint();engine.session.tracks[size_t(editor)].wave=wave.getSelectedId()-1;rerender(editor);}};
        addAndMakeVisible(viewport);viewport.setViewedComponent(&laneList,false);viewport.setScrollBarsShown(true,false);
        sync();colours();setSize(1120,700);auto err=engine.initialise();msg(err.isEmpty()?"Drop audio here or add a track.":err);startTimerHz(20);
    }
    ~MainView()override{stopTimer();setLookAndFeel(nullptr);}
    void resized()override{
        auto r=getLocalBounds();auto top=r.removeFromTop(112).reduced(15,9);auto tools=top.removeFromTop(31);settings.setBounds(tools.removeFromRight(85));theme.setBounds(tools.removeFromRight(70).reduced(3,0));open.setBounds(tools.removeFromRight(71).reduced(3,0));import.setBounds(tools.removeFromRight(82).reduced(3,0));project.setBounds(tools);
        top.removeFromTop(8);auto right=top.removeFromRight(260);save.setBounds(right.removeFromLeft(112).reduced(3,0));exportBtn.setBounds(right.reduced(3,0));auto centre=top.removeFromRight(370);clock.setBounds(centre.removeFromLeft(180));bpm.setBounds(centre.removeFromLeft(107).reduced(3,5));metre.setBounds(centre.reduced(3,5));add.setBounds(top.removeFromLeft(140).reduced(1,2));undo.setBounds(top.removeFromLeft(70).reduced(3,2));click.setBounds(top.removeFromLeft(78).reduced(3,2));
        auto footer=r.removeFromBottom(30);status.setBounds(footer.reduced(15,0));transport=r.removeFromBottom(104);auto tr=transport.reduced(16,16);int w=tr.getWidth()/6;for(auto* b:{&synthBtn,&drumsBtn,&tune,&rewind,&play,&rec})b->setBounds(tr.removeFromLeft(w).reduced(5,3));
        bool editing=editor>=0;for(auto* b:{&quant,&revert})b->setVisible(editing);gridBox.setVisible(editing);wave.setVisible(editing&&engine.session.tracks[size_t(editor)].kind==1);
        editBounds={};if(editing){editBounds=r.removeFromBottom(std::min(260,r.getHeight()/2));auto eb=editBounds.reduced(12,5).removeFromTop(30);revert.setBounds(eb.removeFromRight(85));quant.setBounds(eb.removeFromRight(108).reduced(3,0));gridBox.setBounds(eb.removeFromRight(90).reduced(3,0));wave.setBounds(eb.removeFromRight(112).reduced(3,0));wave.setSelectedId(engine.session.tracks[size_t(editor)].wave+1,dontSendNotification);}
        viewport.setBounds(r.reduced(13,10));int listWidth=std::max(1,viewport.getWidth()-16);laneList.setSize(listWidth,std::max(viewport.getHeight(),int(rows.size())*rowHeight));for(int i=0;i<int(rows.size());++i)rows[size_t(i)]->setBounds(0,i*rowHeight,listWidth,rowHeight);
    }
    void paint(Graphics& g)override{
        auto p=look.palette;g.fillAll(p.background());g.setColour(p.deck());g.fillRect(0,0,getWidth(),112);g.fillRect(transport);g.fillRect(0,getHeight()-30,getWidth(),30);g.setColour(p.ink());g.fillRect(0,109,getWidth(),3);g.fillRect(0,transport.getY(),getWidth(),3);g.setColour(rgb(0x18181b));g.fillRoundedRectangle(clock.getBounds().toFloat().reduced(1),8);g.setColour(p.ink());g.setFont(FontOptions(15,Font::bold));if(rows.empty())g.drawText("DROP AUDIO OR ADD A TRACK",viewport.getBounds(),Justification::centred);
        drawRoll(g);
    }
    void timerCallback()override{
        double pos;bool playing,recording,full;{const ScopedLock g(engine.lock);pos=engine.pos/rate;playing=engine.playing;recording=engine.recording;full=engine.full;}
        auto secs=int(pos);clock.setText(String::formatted("%02d:%02d.%d",secs/60,secs%60,int(pos*10)%10),dontSendNotification);play.setButtonText(playing&&!recording?"PAUSE":"PLAY");rec.setButtonText(recording?"STOP":"REC");if(recording&&full){stop();msg("Recording limit reached (5 minutes)");}for(auto& row:rows)row->repaint();if(editor>=0)repaint(editBounds);
    }
    bool isInterestedInFileDrag(const StringArray&)override{return true;}
    void filesDropped(const StringArray& paths,int,int)override{for(auto& path:paths)loadAudio(File(path));}
    bool keyPressed(const KeyPress& k)override{
        auto c=k.getTextCharacter();auto ctrl=k.getModifiers().isCommandDown()||k.getModifiers().isCtrlDown();
        if(ctrl){switch(std::tolower(c<128?int(c):0)){case 's':saveProject();return true;case 'o':open.triggerClick();return true;case 'e':exportAudio();return true;case 'z':undoChange();return true;}}
        if(k==KeyPress::spaceKey){togglePlay();return true;}if(k==KeyPress::returnKey){rewind.triggerClick();return true;}
        if(k==KeyPress::deleteKey&&editor>=0&&activeNote>=0&&editingAllowed()){auto& notes=engine.session.tracks[size_t(editor)].notes;if(activeNote<int(notes.size())){checkpoint();notes.erase(notes.begin()+activeNote);activeNote=-1;rerender(editor);}return true;}
        if(c=='r'||c=='R'){toggleRec();return true;}if(c>='0'&&c<='9'&&editingAllowed()){int i=int(c-'1');if(i<int(engine.session.tracks.size())){const ScopedLock g(engine.lock);engine.armed=i;}return true;}
        if(editor>=0){auto& t=engine.session.tracks[size_t(editor)];String keys=t.kind==2?"asdfghjk":"awsedftgyhujkolp";int j=keys.indexOfChar(juce_wchar(std::tolower(c<128?int(c):0)));if(j>=0){engine.preview(t.kind==2?j:60+j,t.kind,t.wave);return true;}}
        return false;
    }
    void mouseDown(const MouseEvent& e)override{
        grabKeyboardFocus();if(editor<0||!gridRect().contains(e.getPosition())||!editingAllowed())return;
        auto& t=engine.session.tracks[size_t(editor)];activeNote=-1;
        for(int i=int(t.notes.size())-1;i>=0;--i)if(noteRect(t.notes[size_t(i)]).contains(e.position)){
            checkpoint();if(t.kind==2||e.mods.isRightButtonDown()){t.notes.erase(t.notes.begin()+i);rerender(editor);return;}
            activeNote=i;dragResize=e.x>noteRect(t.notes[size_t(i)]).getRight()-7;dragOffset=timeAt(e.x)-t.notes[size_t(i)].start;repaint(editBounds);return;
        }
        if(e.mods.isRightButtonDown())return;checkpoint();auto step=scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm);auto start=std::floor(timeAt(e.x)/step)*step;int key=keyAt(e.y);t.notes.push_back({key,start,t.kind==2?.06:step,.8});activeNote=int(t.notes.size())-1;dragResize=false;dragOffset=0;engine.preview(key,t.kind,t.wave);rerender(editor);
    }
    void mouseDrag(const MouseEvent& e)override{
        if(editor<0||activeNote<0||!editingAllowed())return;auto& t=engine.session.tracks[size_t(editor)];if(activeNote>=int(t.notes.size())||t.kind==2)return;
        auto& n=t.notes[size_t(activeNote)];auto step=e.mods.isAltDown()?.001:scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm);if(dragResize)n.length=std::max(step,std::round((timeAt(e.x)-n.start)/step)*step);else{n.start=std::max(0.,std::round((timeAt(e.x)-dragOffset)/step)*step);n.key=keyAt(e.y);n.original=-1;}repaint(editBounds);
    }
    void mouseUp(const MouseEvent&)override{if(editor>=0&&activeNote>=0&&editingAllowed())rerender(editor);}
};
class ScratchApp : public JUCEApplication {
    class Window:public DocumentWindow{
    public:Window():DocumentWindow("Scratch",rgb(0x231f20),DocumentWindow::allButtons){setUsingNativeTitleBar(true);setResizable(true,true);setResizeLimits(850,520,2400,1600);setContentOwned(new MainView(),true);centreWithSize(1120,700);setVisible(true);}
    void closeButtonPressed()override{JUCEApplication::getInstance()->systemRequestedQuit();}
    };
    std::unique_ptr<Window> window;
public:
    const String getApplicationName()override{return "Scratch";}
    const String getApplicationVersion()override{return "0.1.0";}
    bool moreThanOneInstanceAllowed()override{return true;}
    void initialise(const String&)override{window=std::make_unique<Window>();}
    void shutdown()override{window.reset();}
};
}
START_JUCE_APPLICATION(ScratchApp)
