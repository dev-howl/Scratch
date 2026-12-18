#include <juce_audio_utils/juce_audio_utils.h>
#include <juce_gui_extra/juce_gui_extra.h>
#include "Core.h"
#include "Tuner.h"
#include <memory>
#include <lame/lame.h>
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
static const char* const presetNames[]={"LEAD","BASS","PAD","INIT"};
static const char* const waveNames[]={"sine","saw","square","triangle"};
static const char* const fields[]={"octave","level","octave","detuneCents","level","noise","glide","volume","rateHz","pitchCents","filterOctaves","cutoffHz","resonance","envAmount","keyTrack","attack","decay","sustain","release","attack","decay","sustain","release"};
static const char* const modules[]={"osc1","osc2","","lfo","filter","filterEnv","ampEnv"};
constexpr int offsets[]={0,2,5,8,11,15,19,23};
struct Range {
    double lo=0,hi=1;int curve=0;
    double norm(double v)const{v=std::clamp(v,lo,hi);return curve==1?std::log(v/lo)/std::log(hi/lo):curve==2?std::sqrt((v-lo)/(hi-lo)):(v-lo)/(hi-lo);}
    double value(double n)const{n=std::clamp(n,0.,1.);return curve==1?lo*std::pow(hi/lo,n):lo+(hi-lo)*(curve==2?n*n:n);}
};
Range rangeFor(int k){
    if(k>=23){if(k>=47)return {};switch((k-23)%3){case 0:return {-12,12};case 1:return {.4,2.5,1};default:return {};}}
    switch(k){case 0:case 2:return {-2,2};case 3:return {-100,100};case 6:return {0,2,2};case 8:return {.05,30,1};case 9:return {0,200,2};case 10:return {0,4};case 11:return {20,20000,1};case 13:return {0,6};default:if(k>=15&&k!=17&&k!=21)return {.001,10,1};return {};}
}
var patchJSON(const Patch& p,String name){
    auto result=object();put(result,"name",name);put(result,"mono",p.mono);
    for(int m=0;m<7;++m){
        auto part=m==2?result:object();
        for(int k=offsets[m];k<offsets[m+1];++k)put(part,fields[k],k==0||k==2?var(int(p.v[k])):var(p.v[k]));
        if(m==0)put(part,"detuneCents",p.detune1);
        if(m==0||m==1||m==3)put(part,"wave",String(waveNames[p.waves[m==3?2:m]]));
        if(m!=2)put(result,modules[m],part);
    }
    return result;
}
Patch decodePatch(const var& data){
    Patch p;p.preset=-1;for(int i=0;i<4;i++)if(get(data,"name").toString()==presetNames[i])p.preset=i;
    p.mono=bool(get(data,"mono"));
    for(int m=0;m<7;++m){
        auto part=m==2?data:get(data,modules[m]);
        for(int k=offsets[m];k<offsets[m+1];++k){auto r=rangeFor(k);double x=double(part.getProperty(fields[k],p.v[k]));if(std::isfinite(x))p.v[k]=std::clamp(x,r.lo,r.hi);}
        if(m==0)p.detune1=std::clamp(double(get(part,"detuneCents")),-100.,100.);
        if(m==0||m==1||m==3)for(int w=0;w<4;++w)if(get(part,"wave").toString()==waveNames[w])p.waves[m==3?2:m]=w;
    }
    return p;
}
struct Track {
    Patch patch;Kit kit;
    std::array<std::array<int,16>,8> pattern{};String soundName="LEAD";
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
    int bpm=100,beats=4;bool hasTempo=false;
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
Font mono(float size){return Font(FontOptions("Consolas",size,Font::bold));}
struct Look : LookAndFeel_V4 {
    Palette palette;
    void refresh(){setColour(Label::textColourId,palette.ink());setColour(TextEditor::textColourId,palette.ink());setColour(TextEditor::backgroundColourId,palette.surface());setColour(ComboBox::backgroundColourId,palette.surface());setColour(ComboBox::textColourId,palette.ink());setColour(Slider::textBoxTextColourId,palette.ink());}
    void drawComboBox(Graphics& g,int w,int h,bool down,int x,int y,int bw,int bh,ComboBox& b)override{
        if(b.getComponentID()!="selector"){LookAndFeel_V4::drawComboBox(g,w,h,down,x,y,bw,bh,b);return;}
        Rectangle<float> r(1,1,float(w-2),float(h-5));g.setColour(palette.dark?Colours::black:palette.ink());g.fillRoundedRectangle(r.translated(0,3),7);
        g.setColour(palette.surface());g.fillRoundedRectangle(r,7);g.setColour(palette.ink());g.drawRoundedRectangle(r,7,2);
        float ax=float(w-18),ay=r.getCentreY();g.drawLine(ax-5,ay-2,ax,ay+3,2);g.drawLine(ax,ay+3,ax+5,ay-2,2);
    }
    void positionComboBoxText(ComboBox& b,Label& l)override{
        if(b.getComponentID()!="selector"){LookAndFeel_V4::positionComboBoxText(b,l);return;}
        l.setColour(Label::textColourId,palette.ink());l.setBounds(9,0,b.getWidth()-39,b.getHeight()-3);l.setFont(mono(15));
    }
    void drawLinearSlider(Graphics& g,int x,int y,int w,int h,float pos,float,float,Slider::SliderStyle,Slider& slider)override{
        const auto mid=float(y+h/2);
        if(slider.getComponentID()=="sensitivity"){
            g.setColour(palette.ink().withAlpha(.16f));g.fillRoundedRectangle(float(x),mid-3.5f,float(w),7,3.5f);
            g.setColour(rgb(0xff4d4d));g.fillRoundedRectangle(float(x),mid-3.5f,std::max(0.f,pos-x),7,3.5f);
            g.setColour(palette.surface());g.fillRoundedRectangle(pos-9,mid-11.5f,18,23,4);
            g.setColour(palette.ink());g.drawRoundedRectangle(pos-8,mid-10.5f,16,21,3,2);return;
        }
        g.setColour(palette.ink().withAlpha(.16f));g.fillRoundedRectangle(float(x),mid-3,float(w),6,3);
        if(slider.getMinimum()==0){g.setColour(rgb(0xff4d4d));g.fillRoundedRectangle(float(x),mid-3,std::max(0.f,pos-x),6,3);}
        g.setColour(palette.surface());g.fillRoundedRectangle(pos-5,mid-8,10,16,2);
        g.setColour(palette.ink());g.drawRoundedRectangle(pos-5,mid-8,10,16,2,2);
    }
    void drawButtonBackground(Graphics& g,Button& b,const Colour& colour,bool hover,bool down)override {
        auto r=b.getLocalBounds().toFloat().reduced(1.5f);
        auto id=b.getComponentID();
        if(id=="tempo"){g.setColour(rgb(0x4ade80));g.fillRoundedRectangle(r.reduced(1,3),6);return;}
        if(id=="slot"){
            Path path,dash;path.addRoundedRectangle(r,11);float d[]={10,5};
            PathStrokeType(3).createDashedStroke(dash,path,d,2);
            g.setColour(palette.ink().withAlpha(hover?.09f:.025f));g.fillPath(path);
            g.setColour(palette.ink().withAlpha(.48f));g.fillPath(dash);return;
        }
        if(id=="lamp"){g.setColour(colour);g.fillEllipse(r);g.setColour(palette.ink());g.drawEllipse(r,2);return;}
        bool lip=id=="rec"||id=="blue";
        r.removeFromBottom(lip?7:4);
        g.setColour(palette.dark?Colours::black:palette.ink());g.fillRoundedRectangle(r.translated(0,lip?7.f:4.f),9);
        if(lip){g.setColour(rgb(id=="rec"?0xb91c1c:0x1d4ed8));g.fillRoundedRectangle(r.translated(0,4),9);}
        if(down)r.translate(0,3);
        auto fill=b.getToggleState()?rgb(id=="arm"?0xff4d4d:0x7df0b0):colour;
        if(!b.isEnabled())fill=palette.deck().interpolatedWith(palette.ink(),.16f);
        g.setColour(hover?fill.brighter(.10f):fill);g.fillRoundedRectangle(r,9);
        g.setColour(palette.ink().withAlpha(b.isEnabled()?1.f:.4f));g.drawRoundedRectangle(r,9,2.8f);
    }
    void drawButtonText(Graphics& g,TextButton& b,bool,bool down)override {
        auto id=b.getComponentID();auto label=b.getButtonText();if(id=="lamp")return;
        auto r=b.getLocalBounds().withTrimmedBottom(id=="rec"||id=="blue"?7:4).translated(0,down?3:0);
        auto fg=id=="blue"||id=="rec"?Colours::white:b.getToggleState()?rgb(0x231f20):palette.ink();
        g.setColour(fg.withAlpha(b.isEnabled()?1.f:.45f));
        int x=r.getCentreX(),y=r.getCentreY();
        if(id=="gear"){
            g.setColour(palette.ink());g.drawEllipse(float(x-5),float(y-5),10,10,3);
            for(int i=0;i<8;++i){auto a=i*pi/4;g.fillRect(x+roundToInt(7*std::sin(a))-1,y+roundToInt(7*std::cos(a))-1,3,3);}return;
        }
        if(id=="tempo"){g.setColour(rgb(0x18181b));g.setFont(mono(15));g.drawText(label,b.getLocalBounds(),Justification::centred);return;}
        if(id=="arm"){g.setColour(b.getToggleState()?Colours::white:rgb(0xff4d4d));g.fillEllipse(float(x-5),float(y-5),10,10);return;}
        if(id=="roll"){g.drawRoundedRectangle(float(x-10),float(y-8),20,16,2,1.6f);for(int j=-6;j<=6;j+=4)g.fillRect(x+j,y-7,2,10);return;}
        g.setFont(mono(id=="small"?13.f:id=="rec"?25.f:id=="play"?21.f:id=="blue"?16.f:17.f));
        if(id=="rec"||id=="play"){
            int a=x-(id=="rec"?38:34);
            if(label=="REC")g.fillEllipse(float(a),float(y-7),14,14);
            else if(label=="PLAY"){Path triangle;triangle.addTriangle(float(a),float(y-7),float(a),float(y+7),float(a+11),float(y));g.fillPath(triangle);}
            else g.fillRect(a-3,y-5,10,10);
            r.removeFromLeft(20);
        }
        g.drawFittedText(label,r.reduced(3,0),Justification::centred,1);
    }
};
class Engine : public AudioIODeviceCallback {
public:
    CriticalSection lock;
    Session session;
    AudioDeviceManager devices;
    double deviceRate=rate,pos=0;
    bool mixInputs=false;bool playing=false,recording=false,full=false;
    int armed=-1,recordTrack=-1;
    double recordRate=rate;
    size_t written=0;
    bool instrumentCapture=false;
    std::vector<Note> performance;
    int liveDrums=-1;
    std::atomic<int> currentStep{-1};
    void drumTick(double increment){
        if(liveDrums<0||liveDrums>=int(session.tracks.size())||!playing)return;
        auto& t=session.tracks[size_t(liveDrums)];
        double unit=rate*15./session.bpm;
        int n=int(std::floor((pos+1.e-6)/unit));
        double trigger=unit*(n+(n%2)*drumEngine.kit.swing/3.);
        if(pos+1.e-6<trigger||pos-increment+1.e-6>=trigger)return;
        int column=n%(session.beats*4);currentStep.store(column);
        for(int row=0;row<8;row++){
            int state=t.pattern[row][column];if(!state)continue;
            double velocity=state==2?1.:.7;drumEngine.fire(row,velocity);
            if(instrumentCapture&&recordTrack==liveDrums&&performance.size()<16384)
                performance.push_back({row,pos/rate,.06,velocity});
        }
    }
    Synth synthEngine;Drums drumEngine;
    std::array<int,128> countdown{};
    void releaseKey(int key){
        if(key<0||key>127)return;
        const ScopedLock g(lock);synthEngine.off(key);countdown[size_t(key)]=0;
        if(instrumentCapture)for(auto it=performance.rbegin();it!=performance.rend();++it)if(it->key==key&&it->length==0){it->length=std::max(1/rate,pos/rate-it->start);break;}
    }
    void silenceKeys(){
        const ScopedLock g(lock);for(int k=0;k<128;++k)if(countdown[k])releaseKey(k);
    }
    void configure(const Track& t){
        const ScopedLock g(lock);
        if(t.kind==1)synthEngine.patch=t.patch;
        if(t.kind==2)drumEngine.kit=t.kit;
    }
    void hit(int key,int kind,int,bool hold=false){
        if(key<0||key>127)return;
        const ScopedLock g(lock);
        if(kind==2)drumEngine.fire(key,.9);
        else{if(countdown[key])releaseKey(key);synthEngine.on(key,.8);countdown[key]=hold?-1:int(deviceRate*.36);}
        if(recording&&instrumentCapture&&session.tracks[size_t(recordTrack)].kind==kind&&performance.size()<16384)
            performance.push_back({key,pos/rate,kind==2?.06:hold?0.:.36,kind==2?.9:.8});
    }
    void preview(int key,int kind,int wave){hit(key,kind,wave);}
    bool startInstrument(){
        const ScopedLock g(lock);
        if(armed<0||armed>=int(session.tracks.size())||!session.tracks[size_t(armed)].kind)return false;
        performance.clear();performance.reserve(16384);recordTrack=armed;
        playing=recording=instrumentCapture=true;full=false;pos=0;return true;
    }
    std::vector<float> capture;
    std::atomic<float> peak{0},outputPeak{0};
    std::array<std::unique_ptr<Tuner>,128> effects;
    void inputEffect(int i,bool enabled,int root,int mode,double amount){
        const ScopedLock g(lock);
        auto& fx=effects.at(size_t(i));
        if(!enabled){fx.reset();return;}
        if(!fx)fx=std::make_unique<Tuner>(deviceRate);
        fx->set(root,mode,amount);
    }
    void resetInput(int i){
        auto& t=session.tracks.at(size_t(i));inputEffect(i,t.monitor&&t.tuned,t.tuneRoot,t.tuneScale,t.tuneStrength);
    }
    void resetInputs(){
        effects={};for(int i=0;i<int(session.tracks.size());i++)resetInput(i);
    }

    Engine()=default;
    ~Engine()override{devices.removeAudioCallback(this);}
    String initialise(){auto err=devices.initialiseWithDefaultDevices(1,2);if(err.isNotEmpty())err=devices.initialiseWithDefaultDevices(0,2);devices.addAudioCallback(this);return err;}
    size_t length() const {size_t n=0;for(auto& t:session.tracks)n=std::max(n,t.audio.size());return n;}
    double duration() const{return std::max(16.,double(length())/rate);}
    void audioDeviceAboutToStart(AudioIODevice* d)override{const ScopedLock guard(lock);deviceRate=d->getCurrentSampleRate();synthEngine.sr=drumEngine.sr=deviceRate;resetInputs();}
    void audioDeviceStopped()override{const ScopedLock guard(lock);playing=false;if(recording)full=true;}
    void audioDeviceIOCallbackWithContext(const float* const* in,int ni,float* const* out,int no,int frames,const AudioIODeviceCallbackContext&)override{
        for(int c=2;c<no;++c)if(out[c])FloatVectorOperations::clear(out[c],frames);
        const ScopedLock guard(lock);
        float maxOut=0,maxPeak=0;bool solo=false;for(auto& t:session.tracks)solo|=t.solo;
        const double step=rate/deviceRate; const auto end=length();
        std::array<std::pair<float,float>,128> gains{};
        auto count=std::min(session.tracks.size(),gains.size());
        for(size_t j=0;j<count;++j)gains[j]=scratch::pan(session.tracks[j].pan);
        for(int i=0;i<frames;++i){
            float input=ni>0&&in&&in[0]?in[0][i]:0;if(mixInputs&&ni>1&&in&&in[1])input=(input+in[1][i])*.5f;maxPeak=std::max(maxPeak,std::abs(input));
            if(recording&&instrumentCapture&&pos>=rate*300)full=true;
            if(recording&&!instrumentCapture&&!full){if(ni<=0||!in||!in[0])full=true;else if(written<capture.size())capture[written++]=input;else full=true;}
            float l=0,r=0;
            for(size_t j=0;j<count;++j){
                auto& t=session.tracks[j]; if(solo?!t.solo:t.mute)continue;
                float s=playing&&(!recording||int(j)!=recordTrack)?scratch::sample(t.tuned&&!t.wet.empty()?t.wet:t.audio,pos):0;
                if(t.monitor&&t.kind==0)s+=(effects[j]?effects[j]->process(input):input)*.65f;
                s*=t.volume;l+=s*gains[j].first;r+=s*gains[j].second;
            }
            for(auto& voice:synthEngine.voices)if(voice.gate&&voice.key>=0&&countdown[voice.key]>0&&--countdown[voice.key]==0)synthEngine.off(voice.key);
            drumTick(step);
            float instrument=(drumEngine.next()+synthEngine.next())*.70710678f;l+=instrument;r+=instrument;
            if((playing||recording)&&session.hasTempo&&session.click){
                double beat=60./session.bpm,seconds=pos/rate;
                int index=int(std::floor(seconds/beat+1.e-9));double phase=std::max(0.,seconds-index*beat);
                if(phase<.04){
                    double hz=index%session.beats==0?1600.:1100.;
                    float tick=float((std::sin(2*pi*hz*phase)>=0?1.:-1.)*std::exp(-phase/.008)*.3);
                    l+=tick;r+=tick;
                }
            }
            maxOut=std::max({maxOut,std::abs(l),std::abs(r)});
            if(no>0&&out[0])out[0][i]=std::clamp(no==1?(l+r)*.5f:l,-1.f,1.f);
            if(no>1&&out[1])out[1][i]=std::clamp(r,-1.f,1.f);
            if(playing||recording)pos+=step;
            if(playing&&!recording&&liveDrums<0&&pos>=end){pos=0;playing=false;}
        }
        peak.store(maxPeak);outputPeak.store(maxOut);
    }
    bool begin(){
        auto* device=devices.getCurrentAudioDevice();if(!device||!device->isPlaying())return false;if(startInstrument())return true;if(device->getActiveInputChannels().isZero())return false;
        return beginCapture(300);
    }
    bool beginCapture(int seconds){
        if(armed<0||armed>=int(session.tracks.size())||session.tracks[size_t(armed)].kind!=0)return false;
        std::vector<float> buffer(size_t(deviceRate*seconds),0);
        const ScopedLock g(lock);capture.swap(buffer);recordRate=deviceRate;written=0;recordTrack=armed;recording=true;full=false;playing=true;pos=0;return true;
    }
    void finish(){
        if(instrumentCapture){
            silenceKeys();{const ScopedLock guard(lock);playing=recording=instrumentCapture=false;pos=0;}
            if(performance.empty())return;
            auto& t=session.tracks[size_t(recordTrack)];auto audio=scratch::render(performance,t.kind==2,t.patch,t.kit);
            const ScopedLock guard(lock);t.notes.swap(performance);t.audio.swap(audio);return;
        }
        std::vector<float> recorded;int index;double sr;
        {const ScopedLock g(lock);if(!recording)return;recording=false;playing=false;pos=0;index=recordTrack;sr=recordRate;capture.swap(recorded);recorded.resize(written);}
        if(recorded.empty())return;
        auto mono=resample(recorded,sr);
        if(index>=0&&index<int(session.tracks.size())){
            auto& t=session.tracks[size_t(index)];Track take;take.audio=std::move(mono);
            take.tuned=t.tuned;take.tuneRoot=t.tuneRoot;take.tuneScale=t.tuneScale;take.tuneStrength=t.tuneStrength;
            applyTuning(take);const ScopedLock guard(lock);t.audio.swap(take.audio);t.wet.swap(take.wet);
        }
    }
};
var encodeRoll(const Track& t,int bpm,int beats){
    var r=t.roll.isObject()?t.roll.clone():object();Array<var> notes;
    for(auto& n:t.notes){auto k=object();put(k,"key",n.key);put(k,"start",n.start);put(k,"length",n.length);put(k,"velocity",n.velocity);if(n.original>=0)put(k,"unquantizedStart",n.original);notes.add(k);}
    put(r,"notes",notes);put(r,"bpm",bpm);
    if(t.kind==1)put(r,"patch",patchJSON(t.patch,t.soundName));
    if(t.kind==2){
        auto kit=object(),pattern=object();Array<var> voices,cells;
        for(int i=0;i<8;++i){auto voice=object();auto settings=t.kit.voices[i];put(voice,"tune",settings.tune);put(voice,"decay",settings.decay);put(voice,"level",settings.level);voices.add(voice);Array<var> row;for(int j=0;j<16;++j)row.add(t.pattern[i][j]);cells.add(var(row));}
        put(pattern,"cells",cells);put(kit,"name",get(t.roll,"kit").getProperty("name","CLEAR"));put(kit,"voices",voices);put(kit,"pattern",pattern);put(kit,"swing",t.kit.swing);put(kit,"volume",t.kit.volume);put(kit,"suggestedBPM",get(t.roll,"kit").getProperty("suggestedBPM",bpm));put(kit,"beatsPerBar",get(t.roll,"kit").getProperty("beatsPerBar",beats));put(r,"kit",kit);
    }
    return r;
}
bool saveArchive(const File& file,const Session& s){
    auto h=object();put(h,"name",s.name);if(s.hasTempo)put(h,"bpm",s.bpm);put(h,"beatsPerBar",s.beats);put(h,"click",s.click);Array<var> layers;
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
    Session s;s.name=get(h,"name").toString();s.hasTempo=int(get(h,"bpm"))>0;s.bpm=std::clamp(int(h.getProperty("bpm",100)),40,240);s.click=bool(get(h,"click"));s.beats=int(get(h,"beatsPerBar"))==3?3:4;
    for(int i=0;i<layers.size();++i){
        auto v=layers[i];if(!v.isObject())return false;
        auto frames=int64(get(v,"frames"));if(frames<0||frames>int64(maxFrames)||frames>f->getNumBytesRemaining()/4)return false;
        Track t;t.metadata=v;t.id=get(v,"id").toString();if(t.id.isEmpty())t.id=Uuid().toDashedString();t.name=get(v,"name").toString();t.colour=std::clamp(int(get(v,"color")),0,3);t.mute=bool(get(v,"muted"));t.pan=std::clamp(float(get(v,"pan")),-1.f,1.f);t.volume=std::clamp(float(v.getProperty("volume",1.0)),0.f,2.f);t.wave=std::clamp(int(get(v,"windowsWave")),0,3);
        t.audio.resize(size_t(frames));if(frames&&f->read(t.audio.data(),int(frames*4))!=frames*4)return false;for(auto& a:t.audio)if(!std::isfinite(a))a=0;
        t.roll=get(v,"roll");if(t.roll.isObject()){t.kind=get(t.roll,"kit").isObject()?2:1;if(t.kind==1&&get(t.roll,"patch").isObject()){auto data=get(t.roll,"patch");t.patch=decodePatch(data);t.soundName=get(data,"name").toString();t.wave=t.patch.waves[0];}
        if(t.kind==2){auto kit=get(t.roll,"kit"),voices=get(kit,"voices");t.kit.swing=std::clamp(double(get(kit,"swing")),0.,1.);t.kit.volume=std::clamp(double(kit.getProperty("volume",.8)),0.,1.);
            auto cells=get(get(kit,"pattern"),"cells");
            for(int y=0;y<std::min(8,cells.size());++y)for(int x=0;x<std::min(16,cells[y].size());++x)t.pattern[y][x]=std::clamp(int(cells[y][x]),0,2);
            for(int j=0;j<std::min(8,voices.size());++j){auto v=voices[j];t.kit.voices[j]={std::clamp(double(get(v,"tune")),-12.,12.),std::clamp(double(get(v,"decay")),.4,2.5),std::clamp(double(get(v,"level")),0.,1.)};}}
        auto notes=get(t.roll,"notes");for(int j=0;j<notes.size();++j){auto n=notes[j];Note note{int(get(n,"key")),double(get(n,"start")),double(get(n,"length")),double(get(n,"velocity")),double(n.getProperty("unquantizedStart",-1.))};if(note.key>=0&&note.key<=(t.kind==2?7:127)&&std::isfinite(note.start)&&std::isfinite(note.length)&&note.start>=0&&note.length>0&&note.start<900)t.notes.push_back(note);}}
        auto tuning=get(v,"tuning");if(tuning.isObject()){t.tuned=true;t.tuneRoot=std::clamp(int(get(tuning,"root")),0,11);t.tuneStrength=std::clamp(double(get(tuning,"sensitivity")),0.,100.);for(int k=0;k<6;++k)if(get(tuning,"scale").toString()==scaleNames[k])t.tuneScale=k;applyTuning(t);}
        s.tracks.push_back(std::move(t));
    }
    if(f->getNumBytesRemaining()!=0)return false;result=std::move(s);return true;
}

class MainView : public Component,private Timer,public FileDragAndDropTarget {
    Engine engine;Look look;AudioFormatManager formats;
    Label project,status,clock;TextButton closeKey,minKey,maxKey,gear{"*"},tempo,add{" + ADD TRACK"},import{"IMPORT"},open{"OPEN"},save{"SAVE"},exportBtn{"EXPORT"},settings{"SETTINGS"},theme{"DARK"},tune{"AUTO TUNE"},rewind{"|<<"},play{"PLAY"},rec{"REC"},synthBtn{"SYNTH"},drumsBtn{"DRUMS"},undo{"UNDO"},click{"CLICK"},quant{"QUANTIZE"},revert{"REVERT"};
    ComboBox bpm,metre,gridBox,wave;
    Viewport viewport;Component laneList;std::unique_ptr<FileChooser> chooser;
    File current;int editor=-1;bool panel=false;int octave=-1,paintMode=-1,lastCell=-1;std::optional<Session> previous;
    std::vector<std::unique_ptr<Component>> rows;
    Rectangle<int> editBounds,transport;
    int activeNote=-1; bool dragResize=false;double dragOffset=0;
    static constexpr int rowHeight=117;
    void msg(String s){status.setText(s,dontSendNotification);}
    void button(TextButton& b,std::function<void()> fn){addAndMakeVisible(b);b.onClick=std::move(fn);b.setWantsKeyboardFocus(false);}
    void colours(){
        look.refresh();auto p=look.palette;
        for(auto* box:{&tuning.target,&tuning.root,&tuning.mode,&exports.target,&gridBox,&wave}){
            box->setColour(ComboBox::textColourId,p.ink());box->setColour(ComboBox::backgroundColourId,p.surface());
        }
        gear.setColour(TextButton::buttonColourId,p.surface());
        for(auto* b:{&add,&import,&open,&settings,&theme,&rewind,&play,&synthBtn,&drumsBtn,&tune,&undo,&click,&quant,&revert})b->setColour(TextButton::buttonColourId,p.surface());
        for(auto* b:{&save,&exportBtn})b->setColour(TextButton::buttonColourId,rgb(0x3b82f6));
        rec.setColour(TextButton::buttonColourId,rgb(0xff4d4d));project.setColour(Label::textColourId,p.ink());status.setColour(Label::textColourId,p.ink());clock.setColour(Label::textColourId,rgb(0x4ade80));rebuild();repaint();
    }
    bool editingAllowed(){if(engine.recording){msg("Stop recording before editing.");return false;}return true;}
    void checkpoint(){previous=engine.session;}
    void stop(){
        bool hasTake;{const ScopedLock guard(engine.lock);hasTake=engine.instrumentCapture?!engine.performance.empty():engine.written>0;}
        engine.finish();msg(hasTake?"Take recorded":"No samples received. Previous take kept.");{const ScopedLock g(engine.lock);engine.playing=false;}rebuild();}
    void togglePlay(){if(engine.recording){stop();return;}const ScopedLock g(engine.lock);if(engine.length()==0&&engine.liveDrums<0){msg("Add or record audio first.");return;}engine.playing=!engine.playing;}
    void toggleRec(){if(engine.recording){stop();return;}if(engine.armed<0){addTrack(0);}if(engine.armed<0)return;checkpoint();if(!engine.begin())msg("Check audio settings and microphone permission. No take was recorded.");else msg("Recording • press R or Space to stop");}
    void addTrack(int kind){if(!editingAllowed())return;if(engine.session.tracks.size()>=128){msg("Track limit reached");return;}checkpoint();{const ScopedLock g(engine.lock);Track t;t.kind=kind;t.wave=t.patch.waves[0];t.name=kind==1?"SYNTH":kind==2?"DRUM":"AUDIO";t.colour=int(engine.session.tracks.size()%4);engine.session.tracks.push_back(std::move(t));engine.armed=int(engine.session.tracks.size())-1;editor=kind?engine.armed:-1;panel=kind!=0;activeNote=-1;}rebuild();viewport.setViewPosition(0,laneList.getHeight());}
    class TrackChoice final : public Component {
        MainView& view;
        struct Key final : TextButton {
            int kind;
            MainView& view;
            Key(MainView& v,int k,String title):TextButton(title),kind(k),view(v){}
            void paintButton(Graphics& g,bool,bool pressed) override {
                auto p=view.look.palette;
                auto face=getLocalBounds().toFloat();
                float depth=kind<0?3.f:4.f, border=kind<0?2.f:3.f, radius=kind<0?7.f:10.f;
                face.removeFromBottom(depth);
                g.setColour(p.dark?Colours::black:p.ink());
                g.fillRoundedRectangle(face.translated(0,depth),radius);
                if(pressed)face.translate(0,depth-1);
                g.setColour(kind<0?p.surface():p.track(kind==1?1:kind==2?3:2));
                g.fillRoundedRectangle(face,radius);
                g.setColour(p.ink());g.drawRoundedRectangle(face.reduced(border/2),radius-border/2,border);
                if(kind<0){g.setFont(mono(16));g.drawText("X",face,Justification::centred);return;}
                auto x=face.getCentreX(),y=face.getY()+33;
                if(kind==1){
                    g.drawRoundedRectangle(x-11.5f,y-9,23,18,2,2.5f);
                    for(int i=-1;i<=1;i++){g.fillRect(x+6*i-1,y-9,2.f,18.f);g.fillRect(x+6*i-2,y-9,4.f,10.f);}
                }else if(kind==2){
                    for(int j=-1;j<=1;++j)for(int i=-1;i<=1;++i)g.fillRoundedRectangle(x+i*8-3.25f,y+j*8-3.25f,6.5f,6.5f,1.8f);
                }else{
                    const int heights[]={5,15,24,11,19,9};
                    for(int i=0;i<6;++i)g.fillRoundedRectangle(x-11+i*4,y-heights[i]*.5f,2.3f,float(heights[i]),1.1f);
                }
                g.setFont(mono(17).withExtraKerningFactor(.06f));
                g.drawText(getButtonText(),face.withTrimmedTop(39),Justification::centred);
            }
        };
        Key synth,drums,audio,cancel;
        TextButton confirm;
        StringArray pending;
        Rectangle<int> card;
    public:
        explicit TrackChoice(MainView& v):view(v),synth(v,1,"SYNTH"),drums(v,2,"DRUM"),audio(v,0,"AUDIO"),cancel(v,-1,"X"){
            setWantsKeyboardFocus(true);setFocusContainerType(FocusContainerType::keyboardFocusContainer);
            for(auto* key:{&synth,&drums,&audio,&cancel})addAndMakeVisible(key);
            cancel.setTitle("Cancel");cancel.onClick=[this]{dismiss();};
            synth.onClick=[this]{selectTrack(1);};drums.onClick=[this]{selectTrack(2);};audio.onClick=[this]{selectTrack(0);};
            confirm.setComponentID("blue");confirm.setColour(TextButton::buttonColourId,rgb(0x3b82f6));addChildComponent(confirm);
            confirm.onClick=[this]{auto files=pending;dismiss();for(auto& path:files)view.loadAudio(File(path));};
        }
        void selectTrack(int kind){dismiss();view.addTrack(kind);}
        void dismiss(){setVisible(false);pending.clear();if(view.isShowing())view.grabKeyboardFocus();view.repaint();}
        void show(StringArray files){
            if(isVisible())return;
            pending=std::move(files);
            for(auto* key:{&synth,&drums,&audio})key->setVisible(pending.isEmpty());
            confirm.setVisible(!pending.isEmpty());
            confirm.setButtonText(pending.size()==1?String("ADD AUDIO TRACK"):"ADD "+String(pending.size())+" AUDIO TRACKS");
            setBounds(view.getLocalBounds());resized();setVisible(true);toFront(true);if(isShowing())grabKeyboardFocus();
        }
        bool keyPressed(const KeyPress& k)override{if(k==KeyPress::escapeKey)dismiss();return true;}
        void resized() override {
            card=getLocalBounds().withSizeKeepingCentre(464,pending.isEmpty()?195:187);
            int x=card.getX()+24,y=card.getY()+24;
            cancel.setBounds(x+382,y,34,31);
            synth.setBounds(x,y+51,128,96);drums.setBounds(x+144,y+51,128,96);audio.setBounds(x+288,y+51,128,96);
            confirm.setBounds(x,y+88,416,51);
        }
        void paint(Graphics& g)override {
            auto p=view.look.palette;
            g.fillAll(p.dark?Colours::black.withAlpha(.51f):rgb(0xaaaaaa).withAlpha(.54f));
            Path shape;shape.addRoundedRectangle(card.toFloat(),17);
            DropShadow(Colours::black.withAlpha(p.dark?.64f:.25f),p.dark?33:19,{0,p.dark?15:7}).drawForPath(g,shape);
            g.setColour(p.deck());g.fillPath(shape);g.setColour(p.ink().withAlpha(.25f));g.strokePath(shape,PathStrokeType(1));
            g.setColour(p.ink());g.setFont(mono(18).withExtraKerningFactor(.08f));
            g.drawText(pending.isEmpty()?"ADD TRACK":"IMPORT AUDIO",card.getX()+24,card.getY()+24,320,31,Justification::centredLeft);
            if(!pending.isEmpty()){
                StringArray names;for(auto& path:pending)names.add(File(path).getFileName());
                g.setFont(mono(15));g.drawFittedText(names.joinIntoString(String::fromUTF8(" · ")),card.getX()+24,card.getY()+65,416,41,Justification::centredLeft,3);
            }
        }
    };
    TrackChoice choice{*this};
    void chooseTrack(StringArray files={}){if(editingAllowed()&&!choice.isVisible())choice.show(std::move(files));}
    void armTrack(int index){
        if(!editingAllowed())return;
        engine.armed=index;
        if(index>=0){panel=engine.session.tracks[size_t(index)].kind!=0;editor=panel?index:-1;activeNote=-1;}
        resized();repaint();
    }
    void showEditor(int i){if(!editingAllowed())return;undoNotes.clear();scrollTime=0;rollWidth=24;highest=65;velocity.setValue(80,dontSendNotification);follow.setToggleState(true,dontSendNotification);editor=editor==i&&!panel?-1:i;panel=false;activeNote=-1;resized();updateRoll();repaint();}
    void instrument(int kind){if(!editingAllowed())return;int i=engine.armed;if(i>=0&&engine.session.tracks[size_t(i)].kind==kind){editor=editor==i&&panel?-1:i;panel=editor>=0;activeNote=-1;resized();repaint();}else addTrack(kind);}
    void rerender(int i){if(i<0||i>=int(engine.session.tracks.size()))return;auto& t=engine.session.tracks[size_t(i)];engine.configure(t);auto audio=scratch::render(t.notes,t.kind==2,t.patch,t.kit);{const ScopedLock g(engine.lock);t.audio=std::move(audio);}repaint();for(auto& row:rows)row->repaint();}
    bool canTune() const {
        for(auto& t:engine.session.tracks)if(!t.kind&&(t.monitor||(!engine.recording&&!t.audio.empty())))return true;
        return false;
    }
    class Preferences final:public Component{
        MainView& view;
        Rectangle<int> card;
        String inputName,outputName,message;
        int choice=0,appearance=1;
        bool persist=false;
        File file()const{return File::getSpecialLocation(File::userApplicationDataDirectory).getChildFile("Scratch").getChildFile("settings.json");}
        void store(){
            if(!persist)return;
            auto prefs=object();put(prefs,"input",inputName);put(prefs,"output",outputName);put(prefs,"channel",choice);put(prefs,"appearance",appearance);
            file().getParentDirectory().createDirectory();file().replaceWithText(JSON::toString(prefs));
        }
        void close(){setVisible(false);view.grabKeyboardFocus();}
        void setAppearance(int a){
            appearance=a;view.look.palette.dark=a==2||(a==0&&Desktop::getInstance().isDarkModeActive());
            view.colours();style();store();
        }
        void style(){
            auto p=view.look.palette;
            for(auto* box:{&input,&output,&channel}){
                box->setColour(ComboBox::textColourId,p.ink());box->setColour(ComboBox::backgroundColourId,p.surface());
            }
            int i=0;
            for(auto* b:{&system,&light,&dark}){b->setColour(TextButton::buttonColourId,p.surface());b->setToggleState(i++==appearance,dontSendNotification);}
            dismiss.setColour(TextButton::buttonColourId,p.surface());repaint();
        }
        void refresh(){
            auto& dm=view.engine.devices;auto* type=dm.getCurrentDeviceTypeObject();
            for(auto* box:{&input,&output}){
                bool in=box==&input;StringArray names=type?type->getDeviceNames(in):StringArray();
                String selected=in?inputName:outputName;
                int index=type?type->getDefaultDeviceIndex(in):-1;
                box->clear(dontSendNotification);
                String label="System default";
                if(index>=0&&index<names.size())label+=String::fromUTF8(" · ")+names[index];
                box->addItem(label,1);box->addItemList(names,2);
                box->setSelectedId(selected.isEmpty()?1:names.indexOf(selected)+2,dontSendNotification);
                box->setEnabled(!view.engine.recording&&!names.isEmpty());
            }
            auto* d=dm.getCurrentAudioDevice();int n=d?d->getInputChannelNames().size():0;
            channel.clear(dontSendNotification);
            for(int i=0;i<n;++i)channel.addItem("Input "+String(i+1),i+1);
            if(n>1)channel.addItem("Inputs 1 + 2 (mono mix)",n+1);
            if(n)channel.setSelectedId(choice<0&&n>1?n+1:std::clamp(choice+1,1,n),dontSendNotification);
            channel.setEnabled(!view.engine.recording&&n>0);style();
        }
        void configure(){
            auto& e=view.engine;auto& dm=e.devices;auto* type=dm.getCurrentDeviceTypeObject();
            if(!type||e.recording)return;
            auto old=dm.getAudioDeviceSetup();auto setup=old;
            auto device=[&](bool in,String name){
                auto names=type->getDeviceNames(in);if(names.contains(name))return name;
                int i=type->getDefaultDeviceIndex(in);return i>=0&&i<names.size()?names[i]:String();
            };
            setup.inputDeviceName=device(true,inputName);setup.outputDeviceName=device(false,outputName);
            setup.useDefaultInputChannels=true;setup.useDefaultOutputChannels=true;
            {const ScopedLock guard(e.lock);e.playing=false;}
            message=dm.setAudioDeviceSetup(setup,true);
            if(message.isEmpty()){
                auto* dev=dm.getCurrentAudioDevice();int n=dev?dev->getInputChannelNames().size():0;
                if(n>0){
                    setup=dm.getAudioDeviceSetup();setup.useDefaultInputChannels=false;setup.inputChannels.clear();
                    setup.inputChannels.setBit(std::clamp(choice,0,n-1));if(choice<0&&n>1)setup.inputChannels.setBit(1);
                    message=dm.setAudioDeviceSetup(setup,true);
                }
            }
            if(message.isNotEmpty()){
                dm.setAudioDeviceSetup(old,true);inputName=old.inputDeviceName;outputName=old.outputDeviceName;
                choice=old.inputChannels.countNumberOfSetBits()>1?-1:std::max(0,old.inputChannels.findNextSetBit(0));
            }else store();
            {const ScopedLock guard(e.lock);e.mixInputs=choice<0;}
            refresh();
        }
    public:
        ComboBox input,channel,output;
        TextButton system{"SYSTEM"},light{"LIGHT"},dark{"DARK"},dismiss{"X"};
        explicit Preferences(MainView& v):view(v){
            setWantsKeyboardFocus(true);setFocusContainerType(FocusContainerType::keyboardFocusContainer);
            for(auto* b:{&system,&light,&dark,&dismiss})addAndMakeVisible(b);
            for(auto* box:{&input,&channel,&output}){box->setComponentID("selector");addAndMakeVisible(box);}
            input.onChange=[this]{inputName=input.getSelectedId()==1?String():input.getText();configure();};
            output.onChange=[this]{outputName=output.getSelectedId()==1?String():output.getText();configure();};
            channel.onChange=[this]{choice=channel.getText().startsWith("Inputs")?-1:channel.getSelectedId()-1;configure();};
            system.onClick=[this]{setAppearance(0);};light.onClick=[this]{setAppearance(1);};dark.onClick=[this]{setAppearance(2);};
            dismiss.onClick=[this]{close();};
        }
        void load(){
            auto f=file();
            if(f.existsAsFile()){
                auto prefs=JSON::parse(f);
                if(prefs.isObject()){
                    inputName=get(prefs,"input").toString();outputName=get(prefs,"output").toString();choice=int(get(prefs,"channel"));
                    setAppearance(std::clamp(int(get(prefs,"appearance")),0,2));configure();
                }
            }
            persist=true;
        }
        void followSystem(){if(appearance==0&&view.look.palette.dark!=Desktop::getInstance().isDarkModeActive())setAppearance(0);}
        void show(){
            if(auto* type=view.engine.devices.getCurrentDeviceTypeObject())type->scanForDevices();
            refresh();setVisible(true);toFront(true);
        }
        void mouseDown(const MouseEvent& e)override{if(!card.contains(e.getPosition()))close();}
        bool keyPressed(const KeyPress& k)override{if(k==KeyPress::escapeKey)close();return true;}
        void resized()override{
            card=getLocalBounds().withSizeKeepingCentre(600,564);
            int x=card.getX()+38,y=card.getY();
            dismiss.setBounds(x+500,y+19,30,31);input.setBounds(x+85,y+103,439,36);
            channel.setBounds(x+85,y+150,439,36);output.setBounds(x+85,y+316,439,36);
            system.setBounds(x,y+456,168,41);light.setBounds(x+178,y+456,168,41);dark.setBounds(x+356,y+456,168,41);
        }
        void paint(Graphics& g)override{
            auto p=view.look.palette;g.fillAll(Colours::black.withAlpha(.32f));int x=card.getX()+38,y=card.getY();
            g.setColour(p.background());g.fillRoundedRectangle(card.toFloat(),14);g.setColour(p.ink());g.drawRoundedRectangle(card.toFloat(),14,3);
            g.fillRoundedRectangle(float(x-16),float(y+20),122,30,7);g.setColour(p.background());g.setFont(mono(15).withExtraKerningFactor(.11f));
            g.drawText("SETTINGS",x-16,y+20,122,30,Justification::centred);
            auto section=[&](int top,int h,String title){
                g.setColour(p.deck());g.fillRoundedRectangle(float(x-16),float(y+top),556,float(h),11);
                g.setColour(p.ink());g.drawRoundedRectangle(float(x-16),float(y+top),556,float(h),11,2);
                g.setFont(mono(13).withExtraKerningFactor(.12f));g.drawText(title,x,y+top+10,320,18,Justification::centredLeft);
            };
            section(64,199,"AUDIO INPUT");section(277,126,"AUDIO OUTPUT");section(417,125,"APPEARANCE");
            g.setFont(mono(12));g.drawText("DEVICE",x,y+103,80,34,Justification::centredLeft);g.drawText("CHANNEL",x,y+150,80,34,Justification::centredLeft);
            g.drawText("LEVEL",x,y+195,80,25,Justification::centredLeft);g.drawText("DEVICE",x,y+316,80,34,Justification::centredLeft);
            float peak=view.engine.peak.load();int db=roundToInt(20*std::log10(std::max(.000001f,peak)));
            g.drawText(!view.engine.devices.getCurrentAudioDevice()?"OFF":db<-94?String::fromUTF8("−∞ dB"):String(db)+" dB",x+464,y+195,60,25,Justification::centredRight);
            for(int i=0;i<36;i++){g.setColour(i*60/36<60+db?rgb(i>32?0xff4d4d:0x4ade80):p.ink().withAlpha(.15f));g.fillRect(x+85+i*10,y+201,8,12);}
            g.setColour(p.ink().withAlpha(.75f));g.drawText(message.isNotEmpty()?message:String("Play or speak and watch the level to check the source is arriving."),x,y+226,524,24,Justification::centredLeft);
            g.drawFittedText(view.engine.recording?"Stop recording to change the output.":"Changing the output stops playback. Wired headphones or an interface give the tightest timing. Bluetooth adds delay.",x,y+359,524,35,Justification::centredLeft,2);
            g.drawText("System follows your Windows light or dark setting.",x,y+505,524,23,Justification::centredLeft);
        }
    } preferences{*this};
    class TempoPanel final:public Component{
        MainView& view;
        Rectangle<int> card;
        std::vector<double> taps;
        void close(){setVisible(false);view.grabKeyboardFocus();}
        void refresh(){
            auto& s=view.engine.session;auto p=view.look.palette;
            for(auto* b:{&minus,&plus,&tap,&three,&four,&metronome,&clear})b->setColour(TextButton::buttonColourId,b==&tap?p.track(3):p.surface());
            three.setToggleState(s.beats==3,dontSendNotification);four.setToggleState(s.beats==4,dontSendNotification);
            metronome.setToggleState(s.click,dontSendNotification);metronome.setButtonText(s.click?"ON":"OFF");
            tap.setButtonText(!s.hasTempo&&!taps.empty()?String::fromUTF8("TAP ×")+String(int(taps.size())):String("TAP TEMPO"));
            view.sync();view.repaint();
        }
        void nudge(int direction){
            auto& s=view.engine.session;int delta=direction*(ModifierKeys::getCurrentModifiers().isShiftDown()?5:1);
            setTempo((s.hasTempo?s.bpm:direction>0?99:101)+delta);
        }
        void setTempo(int value){
            auto& s=view.engine.session;
            {const ScopedLock guard(view.engine.lock);s.hasTempo=value!=0;s.bpm=value?std::clamp(value,40,240):100;}
            refresh();
        }
    public:
        TextButton minus{"-"},plus{"+"},tap,three{"3/4"},four{"4/4"},metronome,clear{"CLEAR BPM"};
        explicit TempoPanel(MainView& v):view(v){
            setWantsKeyboardFocus(true);setFocusContainerType(FocusContainerType::keyboardFocusContainer);
            for(auto* b:{&minus,&plus,&tap,&three,&four,&metronome,&clear})addAndMakeVisible(b);
            minus.onClick=[this]{nudge(-1);};plus.onClick=[this]{nudge(1);};
            tap.onClick=[this]{tapAt(Time::getMillisecondCounterHiRes());};
            three.onClick=[this]{setMeter(3);};four.onClick=[this]{setMeter(4);};
            metronome.onClick=[this]{{const ScopedLock guard(view.engine.lock);auto& s=view.engine.session;s.click=!s.click;}refresh();};
            clear.onClick=[this]{taps.clear();setTempo(0);};
        }
        void setMeter(int beats){{const ScopedLock guard(view.engine.lock);view.engine.session.beats=beats;}refresh();}
        void tapAt(double now){
            if(!taps.empty()&&now-taps.back()>2000)taps.clear();
            taps.push_back(now);if(taps.size()>7)taps.erase(taps.begin());
            double dt=now-taps.front();
            if(dt>0)setTempo(roundToInt(60000.*(taps.size()-1)/dt));else refresh();
        }
        void show(){refresh();resized();setVisible(true);toFront(true);}
        void mouseDown(const MouseEvent& e)override{if(!card.contains(e.getPosition()))close();}
        bool keyPressed(const KeyPress& k)override{if(k==KeyPress::escapeKey)close();return true;}
        void resized()override{
            card={getWidth()-422,99,272,278};int x=card.getX()+14,y=card.getY()+14;
            minus.setBounds(x+108,y,32,34);plus.setBounds(x+212,y,32,34);tap.setBounds(x,y+47,244,42);
            three.setBounds(x+186,y+102,58,34);four.setBounds(x+118,y+102,58,34);
            metronome.setBounds(x+190,y+148,54,34);clear.setBounds(x+143,y+218,101,32);
        }
        void paint(Graphics& g)override{
            auto p=view.look.palette;auto& s=view.engine.session;
            int x=card.getX()+14,y=card.getY()+14;
            g.setColour(p.dark?Colours::black:p.ink());g.fillRoundedRectangle(card.translated(2,4).toFloat(),13);
            g.setColour(p.deck());g.fillRoundedRectangle(card.toFloat(),13);g.setColour(p.ink());g.drawRoundedRectangle(card.toFloat(),13,2);
            g.setFont(mono(14));g.drawText("TEMPO",x,y,80,32,Justification::centredLeft);
            g.drawText("TIME",x,y+102,80,32,Justification::centredLeft);g.drawText("CLICK",x,y+148,80,32,Justification::centredLeft);
            g.setFont(mono(30));g.drawText(s.hasTempo?String(s.bpm):String("--"),x+140,y,72,32,Justification::centred);
            g.setFont(mono(11));g.drawText("Use wired headphones for best timing.",x,y+190,244,18,Justification::centredLeft);
            if(!s.hasTempo&&s.click){g.setColour(rgb(0xff4d4d));g.drawText("SET A TEMPO FIRST",x,y+218,140,30,Justification::centredLeft);}
        }
    } tempoPanel{*this};
    class TunePanel final:public Component {
        MainView& view;
        int idx=-1;
        Rectangle<int> card;
        Track& track(){return view.engine.session.tracks[size_t(idx)];}
        void restore(){if(idx>=0)view.engine.resetInput(idx);}
        void update(){
            auto& t=track();auto& e=view.engine;
            preview.setButtonText(preview.getToggleState()?"PREVIEW ON":"PREVIEW OFF");
            bypass.setEnabled(t.tuned||preview.getToggleState());
            if(t.monitor)e.inputEffect(idx,preview.getToggleState(),root.getSelectedItemIndex(),mode.getSelectedItemIndex(),strength.getValue());
            repaint();
        }
        void select(){
            restore();idx=target.getSelectedId()-1;
            auto& t=track();
            root.setSelectedItemIndex(t.tuned?t.tuneRoot:0,dontSendNotification);
            mode.setSelectedItemIndex(t.tuned?t.tuneScale:0,dontSendNotification);
            strength.setValue(t.tuned?t.tuneStrength:85,dontSendNotification);
            preview.setVisible(t.monitor);preview.setToggleState(t.monitor&&t.tuned,dontSendNotification);
            resized();update();
        }
        void close(int action){
            if(action>=0){
                auto& e=view.engine;auto& t=track();
                if(!e.recording)view.checkpoint();
                Track change;change.tuned=action==1;change.tuneRoot=root.getSelectedItemIndex();
                change.tuneScale=mode.getSelectedItemIndex();change.tuneStrength=strength.getValue();
                if(!e.recording||e.recordTrack!=idx){change.audio=t.audio;applyTuning(change);}
                const ScopedLock guard(e.lock);
                t.tuned=change.tuned;t.tuneRoot=change.tuneRoot;t.tuneScale=change.tuneScale;
                t.tuneStrength=change.tuneStrength;t.wet.swap(change.wet);
            }
            restore();idx=-1;setVisible(false);view.grabKeyboardFocus();view.repaint();
        }
    public:
        ComboBox target,root,mode;
        Slider strength;
        TextButton preview,bypass{"BYPASS"},cancel{"CANCEL"},apply{"APPLY"};
        explicit TunePanel(MainView& v):view(v){
            setWantsKeyboardFocus(true);setFocusContainerType(FocusContainerType::keyboardFocusContainer);
            for(auto* b:{&preview,&bypass,&cancel,&apply})addAndMakeVisible(b);
            for(auto* box:{&target,&root,&mode}){addAndMakeVisible(box);box->setComponentID("selector");}
            root.addItemList(StringArray{"C","C#","D","D#","E","F","F#","G","G#","A","A#","B"},1);
            for(int i=0;i<6;i++)mode.addItem(String(scaleNames[i]).toUpperCase(),i+1);
            strength.setSliderStyle(Slider::LinearHorizontal);strength.setTextBoxStyle(Slider::NoTextBox,false,0,0);
            strength.setRange(0,100,1);strength.setComponentID("sensitivity");addAndMakeVisible(strength);
            preview.setClickingTogglesState(true);apply.setComponentID("blue");
            preview.onClick=strength.onValueChange=mode.onChange=root.onChange=[this]{if(idx>=0)update();};
            target.onChange=[this]{if(isVisible()&&target.getSelectedId()>0)select();};
            cancel.onClick=[this]{close(-1);};apply.onClick=[this]{close(1);};bypass.onClick=[this]{close(0);};
        }
        void show(){
            auto& e=view.engine;auto p=view.look.palette;
            target.clear(dontSendNotification);int first=0;
            for(bool live:{true,false})for(int i=0;i<int(e.session.tracks.size());++i){
                auto& t=e.session.tracks[size_t(i)];
                if(t.kind||t.monitor!=live||(!live&&(e.recording||t.audio.empty())))continue;
                target.addItem((live?String::fromUTF8("MONITOR · "):String())+String(i+1).paddedLeft('0',2)+"  "+t.name.toUpperCase(),i+1);
                if(!first||e.armed==i)first=i+1;
            }
            if(!first)return;
            for(auto* b:{&cancel,&preview})b->setColour(TextButton::buttonColourId,p.surface());
            bypass.setColour(TextButton::buttonColourId,p.track(3));apply.setColour(TextButton::buttonColourId,rgb(0x2563eb));
            target.setSelectedId(first,dontSendNotification);setVisible(true);toFront(true);select();
        }
        bool keyPressed(const KeyPress& k)override{if(k==KeyPress::escapeKey)close(-1);return true;}
        void resized()override{
            if(idx<0)return;
            card=getLocalBounds().withSizeKeepingCentre(476,track().monitor?342:310);
            int x=card.getX()+26,y=card.getY()+26;
            preview.setBounds(x+312,y,112,34);target.setBounds(x+64,y+54,360,39);
            root.setBounds(x+42,y+110,86,39);mode.setBounds(x+196,y+110,228,39);
            strength.setBounds(x+108,y+166,258,32);
            int bottom=card.getBottom()-68;
            bypass.setBounds(x,bottom,100,46);cancel.setBounds(x+202,bottom,96,46);apply.setBounds(x+312,bottom,112,49);
        }
        void paint(Graphics& g)override{
            if(idx<0)return;
            auto p=view.look.palette;g.fillAll(Colours::black.withAlpha(.36f));
            g.setColour(Colours::black);g.fillRoundedRectangle(card.translated(0,6).toFloat(),17);
            g.setColour(p.deck());g.fillRoundedRectangle(card.toFloat(),17);g.setColour(p.ink());g.drawRoundedRectangle(card.toFloat(),17,3);
            int x=card.getX()+26,y=card.getY()+26;
            g.setFont(mono(21));g.drawText("AUTO TUNE",x,y,240,34,Justification::centredLeft);
            g.setFont(mono(15));g.drawText("TRACK",x,y+54,60,36,Justification::centredLeft);
            g.drawText("KEY",x,y+110,40,36,Justification::centredLeft);g.drawText("MODE",x+148,y+110,48,36,Justification::centredLeft);
            g.drawText("SENSITIVITY",x,y+166,108,32,Justification::centredLeft);
            g.drawText(String(int(strength.getValue()))+"%",x+380,y+166,44,32,Justification::centredRight);
            if(track().monitor){g.setFont(mono(13));g.drawText(String::fromUTF8("MONITOR + PLAYBACK · ORIGINAL AUDIO KEPT"),x,y+214,424,18,Justification::centredLeft);}
        }
    } tuning{*this};
    void tuningMenu(){if(canTune())tuning.show();}
    void quantizeAll(bool restore){if(editor<0||!editingAllowed())return;checkpoint();auto& t=engine.session.tracks[size_t(editor)];for(auto& n:t.notes)scratch::quantize(n,restore?-1:gridBox.getSelectedId()-1,engine.session.bpm);rerender(editor);}
    void pick(String title,String filter,int flags,std::function<void(File)> done,File start={}){
        chooser=std::make_unique<FileChooser>(title,start,filter);chooser->launchAsync(flags,[safe=Component::SafePointer<MainView>(this),done=std::move(done)](const FileChooser& c){if(safe&&c.getResult()!=File{})done(c.getResult());});
    }
    void saveProject(bool as=false){if(!editingAllowed())return;auto commit=[this](File f){f=f.withFileExtension("scratch");engine.session.name=project.getText();if(saveArchive(f,engine.session)){current=f;msg("Saved "+f.getFileName());}else msg("Could not save project");};if(!as&&current!=File{})commit(current);else pick("Save project","*.scratch",FileBrowserComponent::saveMode|FileBrowserComponent::canSelectFiles|FileBrowserComponent::warnAboutOverwriting,commit,File::getSpecialLocation(File::userDocumentsDirectory).getChildFile(project.getText()+".scratch"));}
    void openProject(File f){if(!editingAllowed())return;Session s;if(!loadArchive(f,s)){msg("Invalid or unsupported Scratch project");return;}checkpoint();{const ScopedLock g(engine.lock);engine.playing=false;engine.pos=0;engine.session=std::move(s);engine.resetInputs();engine.armed=engine.session.tracks.empty()?-1:0;}editor=-1;current=f;sync();rebuild();msg("Opened "+f.getFileName());}
    void loadAudio(File f){
        if(!editingAllowed())return;if(f.hasFileExtension("scratch")){openProject(f);return;}if(engine.session.tracks.size()>=128)return;
        std::unique_ptr<AudioFormatReader> reader(formats.createReaderFor(f));if(!reader||reader->lengthInSamples<=0||reader->sampleRate<=0||reader->lengthInSamples/reader->sampleRate>900||reader->lengthInSamples>100000000){msg("Unsupported audio (max 15 minutes)");return;}
        AudioBuffer<float> buffer(int(std::min(2u,reader->numChannels)),int(reader->lengthInSamples));if(!reader->read(&buffer,0,buffer.getNumSamples(),0,true,true)){msg("Audio decoding failed");return;}
        std::vector<float> mono(size_t(buffer.getNumSamples()));for(int i=0;i<buffer.getNumSamples();++i)mono[size_t(i)]=buffer.getNumChannels()==2?.5f*(buffer.getSample(0,i)+buffer.getSample(1,i)):buffer.getSample(0,i);
        Track t;t.name=f.getFileNameWithoutExtension();t.audio=resample(mono,reader->sampleRate);t.colour=int(engine.session.tracks.size()%4);checkpoint();{const ScopedLock g(engine.lock);engine.session.tracks.push_back(std::move(t));engine.armed=int(engine.session.tracks.size())-1;}rebuild();msg("Imported "+f.getFileName());
    }
    static bool stereoMix(const Session& s){
        for(auto& t:s.tracks)if(!t.mute&&!t.audio.empty()&&std::abs(t.pan)>.001f)return true;
        return false;
    }
    static void tempoChunks(OutputStream& out,const Session& s,size_t frames){
        if(!s.hasTempo||s.bpm<1||s.bpm>999)return;
        out.write("acid",4);out.writeInt(24);out.writeInt(0);out.writeShort(0);out.writeShort(short(-32768));out.writeInt(0);
        out.writeInt(std::max(1,roundToInt(double(frames)*s.bpm/(60.*rate))));
        out.writeShort(4);out.writeShort(s.beats==3?3:4);out.writeFloat(float(s.bpm));
        String digits(s.bpm);int n=digits.length();
        out.write("id3 ",4);out.writeInt(21+n);out.write("ID3",3);out.writeByte(3);
        out.writeInt(0);out.writeByte(0);out.writeByte(char(11+n));out.write("TBPM",4);
        out.writeIntBigEndian(1+n);out.writeShort(0);out.writeByte(0);out.write(digits.toRawUTF8(),size_t(n));
        if((21+n)%2)out.writeByte(0);
    }
    static bool writeMix(File f,const Session& s,int stem,size_t length){
        const bool stereo=stem<0&&stereoMix(s);
        int channels=stereo?2:1;
        if(!length||length>(0xffffffffull-256)/(3*channels))return false;
        std::vector<float> left(length),right(stereo?length:0);
        for(size_t j=0;j<s.tracks.size();j++){
            auto& t=s.tracks[j];if(stem>=0?int(j)!=stem:t.mute)continue;
            auto& data=t.tuned&&!t.wet.empty()?t.wet:t.audio;auto gains=scratch::pan(t.pan);
            for(size_t i=0;i<std::min(length,data.size());i++){
                float value=data[i]*std::clamp(t.volume,0.f,1.f);
                if(stereo){left[i]+=value*gains.first;right[i]+=value*gains.second;}else left[i]+=value;
            }
        }
        if(stem<0){
            std::vector<float> gain(length);float next=1;
            for(size_t i=length;i-->0;){
                float peak=std::max(std::abs(left[i]),stereo?std::abs(right[i]):0.f);
                gain[i]=next=std::min(next+1.f/192,peak>.98f?.98f/peak:1.f);
            }
            float previous=1;
            for(size_t i=0;i<length;i++){
                previous=std::min(previous+1.f/2880,gain[i]);
                left[i]*=previous;if(stereo)right[i]*=previous;
            }
        }
        TemporaryFile tmp(f);auto out=tmp.getFile().createOutputStream();if(!out||!out->openedOk())return false;
        if(f.hasFileExtension("wav")){
            out->write("RIFF",4);out->writeInt(0);out->write("WAVEfmt ",8);out->writeInt(16);out->writeShort(1);
            out->writeShort(short(channels));out->writeInt(48000);out->writeInt(144000*channels);
            out->writeShort(short(3*channels));out->writeShort(24);out->write("data",4);out->writeInt(int(length*3*channels));
            auto sample24=[&](float x){
                int32_t q=int32_t(std::round(std::clamp(x,-1.f,1.f)*8388607));
                out->writeByte(char(q));out->writeByte(char(q>>8));out->writeByte(char(q>>16));
            };
            for(size_t i=0;i<length;i++){sample24(left[i]);if(stereo)sample24(right[i]);}
            if(out->getPosition()%2)out->writeByte(0);
            tempoChunks(*out,s,length);auto end=out->getPosition();
            if(!out->setPosition(4)||!out->writeInt(int(end-8))||!out->setPosition(end))return false;
        }else{
            std::unique_ptr<lame_global_flags,decltype(&lame_close)> encoder(lame_init(),lame_close);
            auto* enc=encoder.get();if(!enc)return false;
            lame_set_num_channels(enc,channels);if(!stereo)lame_set_mode(enc,MONO);
            lame_set_in_samplerate(enc,48000);lame_set_out_samplerate(enc,48000);
            lame_set_VBR(enc,vbr_off);lame_set_brate(enc,320);lame_set_bWriteVbrTag(enc,0);
            if(s.hasTempo){id3tag_init(enc);id3tag_add_v2(enc);id3tag_set_fieldvalue(enc,("TBPM="+String(s.bpm)).toRawUTF8());}
            if(lame_init_params(enc)<0)return false;
            std::array<unsigned char,16384> bytes{};
            for(size_t base=0;base<length;base+=4096){
                int frames=int(std::min(size_t(4096),length-base));
                int n=lame_encode_buffer_ieee_float(enc,left.data()+base,(stereo?right:left).data()+base,frames,bytes.data(),int(bytes.size()));
                if(n<0||!out->write(bytes.data(),size_t(n)))return false;
            }
            int tail=lame_encode_flush(enc,bytes.data(),int(bytes.size()));if(tail<0||!out->write(bytes.data(),size_t(tail)))return false;
        }
        out->flush();bool ok=out->getStatus().wasOk();out.reset();return ok&&tmp.overwriteTargetFileWithTemporary();
    }
    class ExportPanel final:public Component {
        MainView& view;
        struct Item {int track;String file,chip;bool skip;};
        std::vector<Item> items;
        bool one=false,compressed=false,busy=false;
        size_t frames=0;
        String statusText;
        Rectangle<int> card;
        struct Rows:Component {
            ExportPanel& panel;
            explicit Rows(ExportPanel& p):panel(p){}
            void paint(Graphics& g)override{panel.drawRows(g);}
        } rows{*this};
        Viewport list;
        void drawRows(Graphics& g){
            auto p=view.look.palette;int y=0;
            for(auto& row:items){
                bool mix=row.track<0;
                auto fill=mix?p.surface():p.track(view.engine.session.tracks[size_t(row.track)].colour);
                int w=getComponentWidth();
                g.setColour(mix?p.track(2):p.surface());g.fillRoundedRectangle(1,float(y+1),float(w-2),42,7);
                g.setColour(p.ink());g.drawRoundedRectangle(1,float(y+1),float(w-2),42,7,2);
                g.fillRoundedRectangle(10,float(y+10),43,24,4);g.setColour(p.surface());g.setFont(mono(12));
                g.drawText(compressed?"MP3":"WAV",10,y+10,43,24,Justification::centred);
                g.setColour(fill);g.fillRoundedRectangle(float(w-254),float(y+9),123,26,4);
                g.setColour(p.ink().withAlpha(row.skip?.55f:1.f));g.setFont(mono(13));
                g.drawText(row.file,62,y,w-322,44,Justification::centredLeft);
                if(row.skip)g.drawHorizontalLine(y+22,62,float(w-261));
                g.drawText(row.chip,w-252,y,119,44,Justification::centred);
                double bytes=compressed?frames*40000./rate:44.+frames*(mix&&stereoMix(view.engine.session)?6:3);
                String size=bytes<1048576?String(std::max(1,roundToInt(bytes/1024)))+" KB":String(bytes/1048576,1)+" MB";
                g.drawText(row.skip?String::fromUTF8("MUTED · SKIPPED"):String(compressed?String::fromUTF8("≈ "):String())+size,w-130,y,120,44,Justification::centredRight);
                y+=53;
            }
        }
        int getComponentWidth()const{return rows.getWidth();}
        void refresh(){
            auto& s=view.engine.session;items.clear();frames=0;statusText.clear();
            String name;bool last=false;
            for(auto c:s.name){
                if(c<128&&(CharacterFunctions::isLetterOrDigit(c)||c=='_'||c=='-')){name+=c;last=false;}
                else if(!last){name+="_";last=true;}
            }
            name=name.trimCharactersAtStart("_").trimCharactersAtEnd("_");if(name.isEmpty())name="SCRATCH";
            auto ext=String(compressed?".mp3":".wav");
            for(int i=0;i<int(s.tracks.size());i++){
                auto& t=s.tracks[size_t(i)];if(t.audio.empty()||(one&&target.getSelectedId()!=i+1))continue;
                bool skip=!one&&t.mute;
                if(!skip)frames=std::max(frames,t.audio.size());
                items.push_back({i,name+(s.hasTempo?"_"+String(s.bpm)+"bpm":String())+"_Layer"+String(i+1)+ext,String(i+1).paddedLeft('0',2)+" "+t.name,skip});
            }
            if(!one&&frames)items.push_back({-1,"Full_Mix"+ext,stereoMix(s)?String::fromUTF8("STEREO · PANNED"):String("ALL UNMUTED"),false});
            full.setToggleState(!one,dontSendNotification);single.setToggleState(one,dontSendNotification);
            wav.setToggleState(!compressed,dontSendNotification);mp3.setToggleState(compressed,dontSendNotification);
            target.setVisible(one);enable();resized();rows.repaint();repaint();
        }
        void enable(){
            target.setEnabled(!busy);
            for(auto* b:{&full,&single,&dismiss})b->setEnabled(!busy);
            for(auto* b:{&save,&wav,&mp3})b->setEnabled(!busy&&frames>0);
        }
        void finish(String message){statusText=message;busy=false;enable();repaint();}
        void write(File dir){
            busy=true;enable();statusText=one?"RENDERING TRACK...":"RENDERING STEMS...";repaint();
            auto task=[session=view.engine.session,plan=items,n=frames,dir]()->String{
                int count=0;
                for(auto& row:plan)if(!row.skip){
                    if(!MainView::writeMix(dir.getChildFile(row.file),session,row.track,n))return "COULD NOT WRITE "+row.file;
                    count++;
                }
                return "SAVED "+String(count)+(count==1?" FILE TO ":" FILES TO ")+dir.getFileName();
            };
            if(testFolder!=File{}){finish(task());return;}
            Component::SafePointer<ExportPanel> safe(this);
            Thread::launch([safe,task=std::move(task)]{
                auto message=task();MessageManager::callAsync([safe,message]{if(safe)safe->finish(message);});
            });
        }
        void close(){if(!busy){setVisible(false);view.grabKeyboardFocus();view.repaint();}}
    public:
        File testFolder;
        TextButton full{"FULL SESSION"},single{"SELECTED TRACK"},dismiss{"X"},save{"EXPORT TO FOLDER"},wav{"WAV"},mp3{"MP3"};
        ComboBox target;
        explicit ExportPanel(MainView& v):view(v){
            setWantsKeyboardFocus(true);setFocusContainerType(FocusContainerType::keyboardFocusContainer);
            for(auto* b:{&full,&single,&dismiss,&save,&wav,&mp3})addAndMakeVisible(b);
            addAndMakeVisible(list);list.setViewedComponent(&rows,false);list.setScrollBarsShown(true,false);
            addChildComponent(target);target.setComponentID("selector");target.onChange=[this]{refresh();};
            full.onClick=[this]{one=false;refresh();};single.onClick=[this]{one=true;refresh();};
            dismiss.onClick=[this]{close();};wav.onClick=[this]{compressed=false;refresh();};mp3.onClick=[this]{compressed=true;refresh();};
            save.setComponentID("blue");save.onClick=[this]{
                if(testFolder!=File{}){write(testFolder);return;}
                view.pick("Choose export folder","*",FileBrowserComponent::openMode|FileBrowserComponent::canSelectDirectories,[this](File dir){if(isVisible())write(dir);});
            };
        }
        void show(){
            auto& s=view.engine.session;int preferred=0,best=0;target.clear(dontSendNotification);
            for(int i=0;i<int(s.tracks.size());i++){
                auto& t=s.tracks[size_t(i)];if(t.audio.empty())continue;
                target.addItem(String(i+1).paddedLeft('0',2)+"  "+t.name.toUpperCase(),i+1);
                int priority=i==view.editor?5:i==view.engine.armed?4:t.solo?3:!t.mute?2:1;
                if(priority>best){best=priority;preferred=i+1;}
            }
            if(!preferred)return;
            for(auto* b:{&full,&single,&dismiss,&wav,&mp3})b->setColour(TextButton::buttonColourId,view.look.palette.surface());
            save.setColour(TextButton::buttonColourId,rgb(0x2563eb));
            target.setSelectedId(preferred,dontSendNotification);one=false;refresh();setVisible(true);toFront(true);
        }
        void mouseDown(const MouseEvent& e)override{if(!card.contains(e.getPosition()))close();}
        bool keyPressed(const KeyPress& k)override{if(k==KeyPress::escapeKey)close();return true;}
        void resized()override{
            int h=std::min(640,330+(one?50:0)+int(items.size())*53);
            card=getLocalBounds().withSizeKeepingCentre(620,h);int x=card.getX()+20,y=card.getY();
            dismiss.setBounds(x+544,y+9,34,30);full.setBounds(x,y+66,284,42);single.setBounds(x+296,y+66,284,42);
            target.setBounds(x,y+120,580,39);int start=y+174+(one?50:0);
            list.setBounds(x,start,580,y+h-151-start);rows.setSize(580-(list.getHeight()<int(items.size())*53?list.getScrollBarThickness():0),int(items.size())*53);
            save.setBounds(x,y+h-137,302,50);wav.setBounds(x+316,y+h-137,125,47);mp3.setBounds(x+455,y+h-137,125,47);
        }
        void paint(Graphics& g)override{
            auto p=view.look.palette;g.fillAll(p.deck().withAlpha(.8f));g.setColour(p.dark?Colours::black:p.ink());g.fillRoundedRectangle(card.translated(6,6).toFloat(),18);
            g.setColour(p.background());g.fillRoundedRectangle(card.toFloat(),18);
            int x=card.getX()+20,y=card.getY(),bottom=card.getBottom();
            g.setColour(p.ink());for(int i=4;i<44;i+=4)g.drawHorizontalLine(y+i,float(x-11),float(x+591));
            g.drawRoundedRectangle(card.toFloat().reduced(1.5f),17,3);g.setColour(p.surface());g.fillRoundedRectangle(float(x+230),float(y+7),120,30,7);
            g.setColour(p.ink());g.drawRoundedRectangle(float(x+230),float(y+7),120,30,7,2);g.setFont(mono(16).withExtraKerningFactor(.11f));g.drawText("EXPORT",x+230,y+7,120,30,Justification::centred);
            int tenth=roundToInt(frames*10./rate);g.setFont(mono(13).withExtraKerningFactor(.05f));
            g.drawText(String::fromUTF8("ZERO-ALIGNED · ")+String(compressed?"320 kbps":"24-BIT")+String::fromUTF8(" / 48 kHz · ")+String::formatted("%02d:%02d.%d",tenth/600,tenth/10%60,tenth%10),x,y+120+(one?50:0),580,20,Justification::centredLeft);
            g.drawText(view.engine.session.hasTempo?String(view.engine.session.bpm)+" BPM EMBEDDED":String("NO BPM SET"),x,y+141+(one?50:0),580,20,Justification::centredLeft);
            g.drawText(statusText,x,bottom-83,580,18,Justification::centredLeft);
            g.setFont(Font(FontOptions(13.f)));g.drawFittedText(one?"Exports only this track, even if muted. Includes track volume and applied tuning.":String::fromUTF8("All stems start at 00:00.0. Use WAV for sample-accurate alignment. Tempo matching depends on your DAW’s import settings."),x,bottom-59,580,42,Justification::topLeft,3);
        }
    } exports{*this};
    void exportAudio(){if(editingAllowed()&&engine.length())exports.show();}
    void sync(){tempo.setButtonText(engine.session.hasTempo?String(engine.session.bpm)+" BPM":String("NO BPM"));project.setText(engine.session.name,dontSendNotification);bpm.setSelectedId(engine.session.bpm,dontSendNotification);metre.setSelectedId(engine.session.beats,dontSendNotification);click.setToggleState(engine.session.click,dontSendNotification);}
    class Lane : public Component {
        MainView& owner;int index;
        Label name;TextButton arm{"R"},monitor{"I"},mute{"M"},solo{"S"},edit{"ROLL"},remove{"X"};Slider vol,pan;
        Rectangle<int> waveform;
        Track& track(){return owner.engine.session.tracks[size_t(index)];}
    public:
        Lane(MainView& v,int i):owner(v),index(i){
            arm.setComponentID("arm");edit.setComponentID("roll");name.setFont(mono(16));auto& t=track();name.setText(t.name,dontSendNotification);name.setEditable(true);addAndMakeVisible(name);name.onTextChange=[this]{if(!owner.editingAllowed())return;const ScopedLock g(owner.engine.lock);track().name=name.getText();};
            auto bind=[&](TextButton& b,bool toggle,std::function<void()> cb){addAndMakeVisible(b);b.setWantsKeyboardFocus(false);b.setClickingTogglesState(toggle);b.setColour(TextButton::buttonColourId,owner.look.palette.surface());b.onClick=std::move(cb);};
            bind(arm,false,[this]{owner.armTrack(owner.engine.armed==index?-1:index);});
            bind(monitor,true,[this]{const ScopedLock g(owner.engine.lock);track().monitor=monitor.getToggleState();owner.engine.resetInput(index);});
            bind(mute,true,[this]{const ScopedLock g(owner.engine.lock);track().mute=mute.getToggleState();});
            bind(solo,true,[this]{const ScopedLock g(owner.engine.lock);track().solo=solo.getToggleState();});
            bind(edit,false,[this]{owner.showEditor(index);});
            bind(remove,false,[this]{if(!owner.editingAllowed())return;MessageManager::callAsync([safe=Component::SafePointer<MainView>(&owner),i=index]{if(safe)safe->removeTrack(i);});});
            monitor.setVisible(t.kind==0);edit.setVisible(t.kind!=0);monitor.setToggleState(t.monitor,dontSendNotification);mute.setToggleState(t.mute,dontSendNotification);solo.setToggleState(t.solo,dontSendNotification);
            for(auto* s:{&vol,&pan}){addAndMakeVisible(*s);s->setSliderStyle(Slider::LinearHorizontal);s->setTextBoxStyle(Slider::NoTextBox,false,45,17);s->setColour(Slider::rotarySliderFillColourId,rgb(0x3b82f6));s->setWantsKeyboardFocus(false);}
            vol.setDoubleClickReturnValue(true,1);pan.setDoubleClickReturnValue(true,0);vol.setRange(0,std::max(1.,double(t.volume)),.01);vol.setValue(t.volume,dontSendNotification);vol.onValueChange=[this]{const ScopedLock g(owner.engine.lock);track().volume=float(vol.getValue());repaint();};
            pan.setRange(-1,1,.01);pan.setValue(t.pan,dontSendNotification);pan.onValueChange=[this]{const ScopedLock g(owner.engine.lock);track().pan=float(pan.getValue());repaint();};
            vol.setTooltip("Track volume");pan.setTooltip("Stereo pan");arm.setTooltip("Arm for recording");monitor.setTooltip("Input monitoring (use headphones)");mute.setTooltip("Mute track");solo.setTooltip("Solo track");remove.setTooltip("Delete track");
        }
        void resized()override{
            name.setBounds(56,15,120,31);vol.setBounds(36,47,108,22);pan.setBounds(36,68,108,22);
            waveform={184,19,getWidth()-467,66};
            auto strip=Rectangle<int>(getWidth()-266,28,256,49);
            for(auto* b:{&arm,track().kind==0?&monitor:&edit,&mute,&solo,&remove}){b->setBounds(strip.removeFromLeft(44));strip.removeFromLeft(8);}
        }
        void paint(Graphics& g)override{
            auto p=owner.look.palette;auto r=getLocalBounds().toFloat().reduced(2);r.setHeight(100);r.removeFromRight(4);
            g.setColour(p.dark?Colours::black:p.ink());g.fillRoundedRectangle(r.translated(4,4),11);
            auto& t=track();g.setColour(p.track(t.colour));g.fillRoundedRectangle(r,11);bool armed=owner.engine.armed==index;g.setColour(armed?rgb(0xb91c1c):p.ink());g.drawRoundedRectangle(r,11,3);g.setColour(armed?rgb(0xff4d4d):p.ink());
            g.fillRoundedRectangle(16,16,37,31,6);g.setColour(p.background());g.setFont(mono(22));g.drawText(String(index+1).paddedLeft('0',2),16,16,37,31,Justification::centred);
            g.setFont(mono(11));g.setColour(p.ink().withAlpha(.72f));
            g.drawText("VOL",16,47,25,22,Justification::centredLeft);g.drawText("PAN",16,68,25,22,Justification::centredLeft);
            g.drawText(String(roundToInt(t.volume*100))+"%",140,47,32,22,Justification::centredRight);
            g.drawText(t.pan==0?String("C"):String(t.pan<0?"L":"R")+String(roundToInt(std::abs(t.pan)*100)),140,68,32,22,Justification::centredRight);
            arm.setToggleState(owner.engine.armed==index,dontSendNotification);g.setColour(p.dark?Colours::black.withAlpha(.3f):Colours::white.withAlpha(.6f));g.fillRoundedRectangle(waveform.toFloat(),7);g.setColour(p.ink());g.drawRoundedRectangle(waveform.toFloat(),7,1.8);
            static unsigned bars[]={0xff9f1c,0x2ec4b6,0x5e60ce,0xf4a261};auto d=owner.engine.duration();auto y=waveform.getCentreY();g.setColour(p.ink().withAlpha(.15f));g.drawHorizontalLine(y,float(waveform.getX()+3),float(waveform.getRight()-3));g.setColour(rgb(bars[t.colour]));
            auto width=std::max(1,waveform.getWidth()-6);for(int x=0;x<width;x+=10){auto begin=size_t(x*d*rate/width);if(begin>=t.audio.size())break;auto end=std::min(t.audio.size(),size_t((x+10)*d*rate/width));float peak=0;for(size_t i=begin;i<end;i+=std::max(size_t(1),(end-begin)/32))peak=std::max(peak,std::abs(t.audio[i]));auto h=std::min(1.f,peak)*float(waveform.getHeight()-8)*.5f;g.fillRect(float(waveform.getX()+3+x),float(y)-std::max(2.f,h),7.f,std::max(4.f,2*h));}
            double pos;{const ScopedLock lock(owner.engine.lock);pos=owner.engine.pos/rate;}g.setColour(rgb(0xff4d4d));g.fillRect(float(waveform.getX()+3+std::clamp(pos/d,0.,1.)*width),float(waveform.getY()+3),2.f,float(waveform.getHeight()-6));
        }
        void mouseDown(const MouseEvent& e)override{if(waveform.contains(e.getPosition())&&!owner.engine.recording){const ScopedLock g(owner.engine.lock);owner.engine.pos=std::clamp(double(e.x-waveform.getX())/std::max(1,waveform.getWidth()),0.,1.)*owner.engine.duration()*rate;}}
    };
    void removeTrack(int i){if(!editingAllowed()||i<0||i>=int(engine.session.tracks.size()))return;checkpoint();{const ScopedLock g(engine.lock);engine.session.tracks.erase(engine.session.tracks.begin()+i);engine.resetInputs();engine.armed=engine.session.tracks.empty()?-1:std::min(i,int(engine.session.tracks.size()-1));}editor=-1;rebuild();}
    void rebuild(){rows.clear();for(int i=0;i<int(engine.session.tracks.size());++i){auto row=std::make_unique<Lane>(*this,i);laneList.addAndMakeVisible(*row);rows.push_back(std::move(row));}resized();repaint();}
    void undoChange(){if(!editingAllowed()||!previous)return;{const ScopedLock g(engine.lock);engine.playing=false;engine.pos=0;std::swap(engine.session,*previous);engine.resetInputs();engine.armed=engine.session.tracks.empty()?-1:0;}editor=-1;sync();rebuild();msg("Undo / redo");}
    TextButton less{"-"},more{"+"},follow{"FOLLOW"},eraseNote{"DELETE"},undoRoll{"UNDO"},exitRoll{"X"};
    Slider velocity;
    int rollWidth=24,highest=65;
    double scrollTime=0;
    std::vector<std::vector<Note>> undoNotes;
    bool validRoll()const{return editor>=0&&!panel&&editor<int(engine.session.tracks.size());}
    void rollCheckpoint(){
        if(!validRoll())return;
        if(undoNotes.size()>=64)undoNotes.erase(undoNotes.begin());
        undoNotes.push_back(engine.session.tracks[size_t(editor)].notes);
    }
    void restoreNotes(){
        if(!validRoll()||undoNotes.empty()||!editingAllowed())return;
        engine.session.tracks[size_t(editor)].notes=std::move(undoNotes.back());undoNotes.pop_back();
        activeNote=-1;rerender(editor);
    }
    void deleteNote(bool all){
        if(!validRoll()||!editingAllowed())return;
        auto& notes=engine.session.tracks[size_t(editor)].notes;
        if(!all&&(activeNote<0||activeNote>=int(notes.size())))return;
        rollCheckpoint();if(all)notes.clear();else notes.erase(notes.begin()+activeNote);
        activeNote=-1;rerender(editor);
    }
    void quantizeSelection(int gridIndex,bool selected){
        if(editor<0||!editingAllowed())return;rollCheckpoint();
        auto& notes=engine.session.tracks[size_t(editor)].notes;
        for(int i=0;i<int(notes.size());i++)if(!selected||i==activeNote)scratch::quantize(notes[size_t(i)],gridIndex,engine.session.bpm);
        rerender(editor);
    }
    void showQuantize(){
        if(!validRoll())return;
        PopupMenu options;
        for(int group=0;group<=(activeNote>=0?1:0);++group){
            options.addSectionHeader(group?"Selected note":"Whole roll");
            for(int i=0;i<7;i++)options.addItem(group*10+1+i,gridBox.getItemText(i).fromFirstOccurrenceOf(" ",false,false)+(i>=4?"  Triplet":""));
        }
        Component::SafePointer<MainView> safe(this);
        options.showMenuAsync(PopupMenu::Options().withTargetComponent(&quant),[safe,track=editor](int id){
            if(id&&safe&&safe->validRoll()&&safe->editor==track)safe->quantizeSelection((id-1)%10,id>10);
        });
    }
    void initRoll(){
        for(auto* b:{&less,&more,&follow,&eraseNote,&undoRoll,&exitRoll,&quant,&revert}){addChildComponent(b);b->setComponentID("small");b->setWantsKeyboardFocus(false);}
        gridBox.setComponentID("selector");revert.setButtonText(String::fromUTF8("↶"));
        less.onClick=[this]{rollWidth=std::max(12,rollWidth-6);repaint();};
        more.onClick=[this]{rollWidth=std::min(54,rollWidth+6);repaint();};
        follow.setClickingTogglesState(true);follow.setToggleState(true,dontSendNotification);
        eraseNote.onClick=[this]{deleteNote(rollRows()==8);};undoRoll.onClick=[this]{restoreNotes();};
        exitRoll.onClick=[this]{showEditor(editor);};
        addChildComponent(velocity);velocity.setSliderStyle(Slider::LinearHorizontal);velocity.setTextBoxStyle(Slider::NoTextBox,false,0,0);
        velocity.setRange(1,100,1);velocity.setValue(80,dontSendNotification);
        velocity.onDragStart=[this]{if(activeNote>=0)rollCheckpoint();};
        velocity.onValueChange=[this]{
            if(!validRoll()||engine.recording)return;auto& notes=engine.session.tracks[size_t(editor)].notes;
            if(activeNote>=0&&activeNote<int(notes.size())){notes[size_t(activeNote)].velocity=velocity.getValue()/100.;if(!velocity.isMouseButtonDown())rerender(editor);}
            repaint(editBounds);
        };
        velocity.onDragEnd=[this]{if(validRoll()&&activeNote>=0)rerender(editor);};
    }
    void layoutRoll(bool editing){
        for(auto* b:{&less,&more,&follow,&eraseNote,&undoRoll,&exitRoll,&quant,&revert}){
            b->setVisible(editing);b->setColour(TextButton::buttonColourId,look.palette.surface());
        }
        velocity.setVisible(editing);gridBox.setVisible(editing);wave.setVisible(false);
        if(!editing)return;
        auto row=editBounds.reduced(16,7).removeFromTop(32);
        auto place=[&](Component& b,int width){b.setBounds(row.removeFromRight(width));row.removeFromRight(7);};
        place(exitRoll,28);place(undoRoll,53);place(eraseNote,80);place(follow,67);place(more,29);place(less,29);
        place(velocity,64);row.removeFromRight(64);place(revert,32);place(quant,94);place(gridBox,112);
        eraseNote.setButtonText(rollRows()==8?"CLEAR ALL":"DELETE");
    }
    void updateRoll(){
        if(!validRoll())return;
        auto& notes=engine.session.tracks[size_t(editor)].notes;
        undoRoll.setEnabled(!undoNotes.empty());eraseNote.setEnabled(rollRows()==8?!notes.empty():activeNote>=0);
        revert.setEnabled(std::any_of(notes.begin(),notes.end(),[](auto& n){return n.original>=0;}));
        less.setEnabled(rollWidth>12);more.setEnabled(rollWidth<54);
        if(follow.getToggleState()&&engine.playing){
            double at=engine.pos/rate,d=rollDuration();
            if(at<scrollTime||at>=scrollTime+d*.95)scrollTime=std::max(0.,at-d*.15);
        }
    }
    void mouseWheelMove(const MouseEvent& e,const MouseWheelDetails& wheel)override{
        if(!validRoll()||!editBounds.contains(e.getPosition()))return;
        if(e.mods.isShiftDown()||rollRows()==8||std::abs(wheel.deltaX)>std::abs(wheel.deltaY)){
            double delta=wheel.deltaX!=0?wheel.deltaX:wheel.deltaY;
            scrollTime=std::clamp(scrollTime-delta*rollDuration(),0.,std::max(0.,engine.duration()+240./engine.session.bpm-rollDuration()));
        }else highest=std::clamp(highest+roundToInt(wheel.deltaY*20),9,127);
        repaint(editBounds);
    }
    Rectangle<int> gridRect()const{return editBounds.reduced(20,0).withTrimmedTop(62).withTrimmedBottom(24).withTrimmedLeft(74);}
    int rollRows()const{return editor>=0&&engine.session.tracks[size_t(editor)].kind==2?8:10;}
    double rollDuration()const{return std::max(1,gridRect().getWidth())*15./engine.session.bpm/rollWidth;}
    int keyAt(int y)const{auto g=gridRect();auto row=std::clamp((y-g.getY())*rollRows()/std::max(1,g.getHeight()),0,rollRows()-1);return rollRows()==8?row:highest-row;}
    int rowAt(int key)const{return rollRows()==8?key:highest-key;}
    double timeAt(int x)const{auto g=gridRect();return scrollTime+std::clamp(double(x-g.getX())/std::max(1,g.getWidth()),0.,.9999)*rollDuration();}
    Rectangle<float> noteRect(const Note& n)const{auto gr=gridRect().toFloat();float rh=gr.getHeight()/rollRows();return {gr.getX()+float((n.start-scrollTime)/rollDuration())*gr.getWidth(),gr.getY()+rowAt(n.key)*rh+1,rollRows()==8?float(rollWidth)*.86f:std::max(4.f,float(n.length/rollDuration())*gr.getWidth()),std::max(2.f,rh-2)};}
    Rectangle<int> pad(int row,int column)const{
        auto grid=editBounds.reduced(15,6).withTrimmedTop(76);int count=engine.session.beats*4;
        int label=222,start=grid.getX()+label;
        int y=grid.getY()+grid.getHeight()*row/8,h=grid.getHeight()*(row+1)/8-grid.getHeight()*row/8;
        if(column<0)return {grid.getX(),y,104,h-5};
        int w=grid.getWidth()-label;
        return {start+column*w/count+(column%4==0?4:0),y,w/count-(column%4==0?8:4),h-3};
    }
    Rectangle<int> pianoKey(int i)const{
        auto area=editBounds.reduced(16,12).removeFromBottom(std::min(64,editBounds.getHeight()/3));
        int white=0;for(int n=0;n<i;++n)if(!black(n))++white;
        int w=area.getWidth()/15;
        return {area.getX()+white*w-(black(i)?w/3:0),area.getY(),black(i)?w*2/3:w,black(i)?area.getHeight()*2/3:area.getHeight()};
    }
    static bool black(int i){return (0x54a&(1<<(i%12)))!=0;}
    int hitIndex(const Track& t,int row,int step)const{return t.pattern[row][step]?step:-1;}
    int dial=-1,mouseNote=-1;
    double initialDial=0;
    std::array<int,256> downKeys{};
    static double& param(Track& t,int k){
        if(k<23)return t.patch.v[size_t(k)];
        if(k>=47)return k==47?t.kit.swing:t.kit.volume;
        auto& d=t.kit.voices[(k-23)/3];
        return (k-23)%3==0?d.tune:(k-23)%3==1?d.decay:d.level;
    }
    Point<int> dialCentre(int k)const{
        int top=editBounds.getY();
        if(k>=47)return {getWidth()-(k==47?229:176),top+23};
        if(k>=23)return {141+36*((k-23)%3),pad((k-23)/3,-1).getCentreY()};
        const int xs[]={111,161,299,349,399,469,519,569,698,748,798,49,99,149,199,271,321,371,421,493,543,593,643};
        return {xs[k],top+(k<11?105:194)};
    }
    int waveX(int n)const{return n==0?26:n==1?214:613;}
    Rectangle<int> waveBox(int n,int i)const{return {waveX(n)+30*(i%2),editBounds.getY()+87+26*(i/2),24,21};}
    void drawDial(Graphics& g,Track& t,int k,const String& title){
        auto p=look.palette;auto at=dialCentre(k).toFloat();auto x=at.x,y=at.y;
        float radius=k<23?18.f:k>=47?14.f:11.f;
        float n=float(rangeFor(k).norm(param(t,k)));
        auto arc=[&](float a,Colour c){Path path;path.addCentredArc(x,y,radius,radius,0,-2.35619f,-2.35619f+4.71238f*a,true);g.setColour(c);g.strokePath(path,PathStrokeType(3.3f,PathStrokeType::curved,PathStrokeType::rounded));};
        arc(1,p.ink().withAlpha(.16f));arc(n,rgb(0xff4d4d));float r=radius-6;
        g.setColour(p.surface());g.fillEllipse(x-r,y-r,2*r,2*r);g.setColour(p.ink());g.drawEllipse(x-r,y-r,2*r,2*r,2);
        float angle=-2.35619f+4.71238f*n;g.drawLine(x+2*std::sin(angle),y-2*std::cos(angle),x+r*std::sin(angle),y-r*std::cos(angle),2.4f);
        g.setFont(mono(10));g.drawText(k==dial?String(param(t,k),2):title,int(x)-24,int(y+radius+2),48,12,Justification::centred);
    }
    void changeDial(Track& t,double value){
        double& v=param(t,dial);double old=v;v=dial==0||dial==2?std::round(value):value;

        engine.configure(t);repaint(editBounds);
    }
    File soundFolder()const{return File::getSpecialLocation(File::userApplicationDataDirectory).getChildFile("Scratch").getChildFile("Sounds");}
    void storeSound(int i){
        auto dialog=new AlertWindow("Save this sound","Give it a name. Saving over one of your own sounds with the same name replaces it.",MessageBoxIconType::NoIcon);
        dialog->addTextEditor("name","","");dialog->addButton("Save",1,KeyPress(KeyPress::returnKey));dialog->addButton("Cancel",0,KeyPress(KeyPress::escapeKey));
        Component::SafePointer<MainView> safe(this);
        dialog->enterModalState(true,ModalCallbackFunction::create([safe,i,dialog](int result){
            if(!safe||!result||i>=int(safe->rows.size()))return;
            auto name=File::createLegalFileName(dialog->getTextEditorContents("name").trim().toUpperCase());
            if(name.isEmpty()){safe->msg("GIVE THE SOUND A NAME FIRST.");return;}
            for(auto title:presetNames)if(name==title){safe->msg("THAT NAME BELONGS TO A BUILT-IN SOUND. PICK ANOTHER.");return;}
            auto& t=safe->engine.session.tracks[size_t(i)];auto folder=safe->soundFolder();
            if(folder.createDirectory().wasOk()&&folder.getChildFile(name+".json").replaceWithText(JSON::toString(patchJSON(t.patch,name)))){
                t.patch.preset=-1;t.soundName=name;safe->msg("SAVED SOUND "+name);safe->repaint();
            }else safe->msg("Could not save sound.");
        }),true);
    }
    void sounds(){
        auto files=soundFolder().findChildFiles(File::findFiles,false,"*.json");PopupMenu menu;int i=editor;
        for(int j=0;j<files.size();++j)menu.addItem(j+3,files[j].getFileNameWithoutExtension());
        menu.addItem(1,"Save current sound...");
        auto name=engine.session.tracks[size_t(i)].soundName;
        auto file=soundFolder().getChildFile(File::createLegalFileName(name)+".json");
        if(file.existsAsFile())menu.addItem(2,"Delete "+name);
        Component::SafePointer<MainView> safe(this);
        menu.showMenuAsync(PopupMenu::Options(),[safe,files,file,i](int id){
            if(!safe||!id||safe->editor!=i)return;
            if(id==1){safe->storeSound(i);return;}
            auto& t=safe->engine.session.tracks[size_t(i)];safe->checkpoint();
            if(id==2){if(!file.moveToTrash())return;t.patch=Patch{};t.soundName="LEAD";}
            else{auto data=JSON::parse(files[id-3].loadFileAsString());if(!data.isObject())return;t.patch=decodePatch(data);t.soundName=get(data,"name").toString();}
            t.wave=t.patch.waves[0];safe->engine.silenceKeys();safe->rerender(i);
        });
    }
    void performancePanel(Graphics& g){
        auto& t=engine.session.tracks[size_t(editor)];auto p=look.palette;int top=editBounds.getY(),w=getWidth();
        g.setColour(rgb(p.dark?0x2a2523:0xfffdf8));g.fillRect(editBounds);g.setColour(p.ink());g.fillRect(0,top,w,3);
        auto cap=[&](Rectangle<int> r,String label,Colour c){
            g.setColour(p.dark?Colours::black:p.ink());g.fillRoundedRectangle(r.toFloat().translated(0,2),5);
            g.setColour(c);g.fillRoundedRectangle(r.toFloat(),5);g.setColour(p.ink());g.drawRoundedRectangle(r.toFloat(),5,2.4f);
            if(c==p.ink())g.setColour(p.background());else if(c==rgb(0x4ade80)||c==rgb(0xffd166))g.setColour(rgb(0x231f20));
            g.setFont(mono(13));g.drawFittedText(label,r.reduced(3,0),Justification::centred,1);
        };
        int y=top+17;
        cap({w-40,y,23,23},"X",p.surface());
        if(t.kind==2){
            g.setFont(mono(11));g.drawText("DRAG TO ADD OR ERASE",16,y,200,25,Justification::centredLeft);
            g.drawText("TIME",w-500,y,45,24,Justification::centred);
            for(int j=0;j<2;++j)cap({w-448+j*40,y,32,22},String(4-j)+"/4",engine.session.beats==4-j?rgb(0x4ade80):p.surface());
            g.setFont(mono(15));g.drawText(String(engine.session.bpm)+" BPM",w-367,top+10,100,20,Justification::centredRight);
            g.setFont(mono(9));g.drawText(String(engine.session.beats)+"/4 FROM THE TOP BAR",w-370,top+31,110,14,Justification::centredRight);
            drawDial(g,t,47,"SWING");drawDial(g,t,48,"VOLUME");
            cap({w-142,y,88,23},"CLEAR ALL",t.notes.empty()?p.deck():rgb(p.dark?0x5a2d2b:0xffd0cc));
            g.setFont(mono(10));for(int i=0;i<3;i++)g.drawText(i==0?"TUNE":i==1?"DECAY":"LEVEL",123+i*36,top+58,36,16,Justification::centred);
            for(int j=0;j<engine.session.beats;j++)g.drawText(String(j+1),pad(0,j*4).getX(),top+58,30,16,Justification::centredLeft);
            const char* labels[]={"A  KICK","S  SNARE","D  CLAP","F  HAT","G  OPEN HAT","H  TOM LOW","J  TOM HIGH","K  CRASH"};
            for(int j=0;j<8;++j){
                cap(pad(j,-1),labels[j],p.surface());
                for(int k=0;k<3;++k)drawDial(g,t,23+j*3+k,"");
                for(int k=0;k<engine.session.beats*4;++k){
                    static constexpr unsigned bars[]={0xff9f1c,0x2ec4b6,0x5e60ce,0xf4a261};auto r=pad(j,k);cap(r,"",hitIndex(t,j,k)>=0?rgb(bars[j%4]):p.surface());
                    if(engine.playing&&engine.currentStep.load()==k){g.setColour(rgb(0xff4d4d));g.drawRoundedRectangle(r.toFloat(),5,3);}
                }
            }
        }else{
            cap({16,y,62,24},"SYNTH",p.ink());
            for(int i=0;i<4;i++)cap({87+i*58,y,50,24},presetNames[i],t.patch.preset==i?rgb(0x4ade80):p.surface());
            cap({319,y,105,24},"MY SOUNDS v",p.surface());
            cap({w-250,y,43,23},"MONO",t.patch.mono?rgb(0xffd166):p.surface());
            cap({w-200,y,43,23},"POLY",!t.patch.mono?rgb(0xffd166):p.surface());
            cap({w-122,y,22,22},"-",p.surface());cap({w-69,y,22,22},"+",p.surface());
            g.setFont(mono(11));g.setColour(p.ink());g.drawText("OCT",w-156,y,35,23,Justification::centred);g.drawText("C"+String(4+octave),w-100,y,31,23,Justification::centred);
            const char* titles[]={"OSC 1","OSC 2","MIX","LFO","FILTER","FILTER ENV","AMP ENV"};
            int left[]={16,204,442,603,16,238,460},width[]={180,230,153,230,214,214,214},tints[]={0,0,-1,3,1,2,2};
            for(int j=0;j<7;++j){
                Rectangle<int> tile(left[j],top+(j<4?63:152),width[j],81);
                g.setColour(tints[j]<0?p.surface():p.track(tints[j]));g.fillRoundedRectangle(tile.toFloat(),9);
                g.setColour(p.ink());g.drawRoundedRectangle(tile.toFloat(),9,2.5f);g.setFont(mono(11));g.drawText(titles[j],tile.getX()+10,tile.getY()+4,120,14,Justification::centredLeft);
            }
            const char* labels[]={"OCT","LEVEL","OCT","DETUNE","LEVEL","NOISE","GLIDE","VOLUME","RATE","PITCH","FILTER","CUTOFF","RES","ENV","KEY","A","D","S","R","A","D","S","R"};
            for(int j=0;j<23;++j)drawDial(g,t,j,labels[j]);
            for(int m=0;m<3;++m)for(int j=0;j<4;++j){
                auto box=waveBox(m,j);int wave=(j+1)%4;cap(box,"",t.patch.waves[m]==wave?rgb(0x4ade80):p.surface());
                Path path;for(int z=0;z<18;++z){float v=box.getCentreY()-float(Synth::osc(wave,(z%9)/9.,0))*5;
                    if(!z)path.startNewSubPath(float(box.getX()+3),v);else path.lineTo(float(box.getX()+3+z),v);}
                g.strokePath(path,PathStrokeType(1.7f));
            }
            String keys="AWSEDFTGYHUJKOLP;";
            for(int pass=0;pass<2;++pass)for(int j=0;j<25;++j)if(int(black(j))==pass){
                auto r=pianoKey(j);int key=60+octave*12+j;
                bool held=key==mouseNote||std::find(downKeys.begin(),downKeys.end(),key+1)!=downKeys.end();
                g.setColour(held?rgb(0x4ade80):pass?rgb(0x231f20):Colours::white);g.fillRect(r);g.setColour(rgb(0x231f20));g.drawRect(r,2);
                g.setFont(mono(10));g.setColour(pass?Colours::white:rgb(0x231f20));
                if(j%12==0)g.drawText("C"+String(key/12-1),r.getX(),r.getBottom()-30,r.getWidth(),15,Justification::centred);
                g.drawText(keys.substring(j,j+1),r.removeFromBottom(15),Justification::centred);
            }
        }
    }
    void panelClick(Point<int> point,bool dragging){
        auto& t=engine.session.tracks[size_t(editor)];int x=point.x,y=point.y-editBounds.getY(),w=getWidth();
        if(!dragging){
            for(int k=t.kind==1?0:23;k<(t.kind==1?23:49);++k)if(point.getDistanceFrom(dialCentre(k))<=(k<23?20:14)){
                if(!editingAllowed())return;
                checkpoint();dial=k;initialDial=rangeFor(k).norm(param(t,k));return;
            }
        }
        if(y<48){
            if(dragging||!editingAllowed())return;
            if(x>=w-45){releaseKeys();panel=false;editor=-1;resized();repaint();return;}
            if(t.kind==2){
                if(x>w-150){checkpoint();const ScopedLock guard(engine.lock);t.pattern={};repaint();}
                else if(x>=w-448&&x<w-368){const ScopedLock lock(engine.lock);engine.session.beats=x<w-408?4:3;sync();repaint();}
            }else{
                if(x>=87&&x<319){int i=(x-87)/58;checkpoint();releaseKeys();t.patch=Patch::factory(i);t.soundName=presetNames[i];t.wave=t.patch.waves[0];rerender(editor);}
                else if(x>=319&&x<425)sounds();
                else if(x>=w-250&&x<w-157){checkpoint();releaseKeys();t.patch.mono=x<w-205;rerender(editor);}
                else if(x>=w-122&&x<w-47)octave=std::clamp(octave+(x<w-100?-1:x>=w-69?1:0),-5,3);
                repaint();
            }
            return;
        }
        if(t.kind==1){
            if(!dragging&&editingAllowed())for(int m=0;m<3;++m)for(int j=0;j<4;++j)if(waveBox(m,j).contains(point)){
                checkpoint();t.patch.waves[m]=(j+1)%4;t.wave=t.patch.waves[0];rerender(editor);return;}
            for(int pass=1;pass>=0;--pass)for(int i=0;i<25;++i)if(int(black(i))==pass&&pianoKey(i).contains(point)){
                int key=60+octave*12+i;if(key!=mouseNote){engine.releaseKey(mouseNote);mouseNote=key;engine.hit(key,1,t.wave,true);repaint(editBounds);}return;}
            return;
        }
        for(int row=0;row<8;++row){
            if(pad(row,-1).contains(point)&&!dragging){engine.hit(row,2,0);return;}
            for(int k=0;k<engine.session.beats*4;++k)if(pad(row,k).contains(point)){
                if(dragging&&(lastCell==row*16+k||paintMode<0))return;
                int index=hitIndex(t,row,k);if(!dragging){if(!engine.recording)checkpoint();paintMode=index<0?1:0;}
                lastCell=row*16+k;
                {const ScopedLock guard(engine.lock);t.pattern[row][k]=paintMode;}
                repaint(editBounds);return;
            }
        }
    }
    void drawRoll(Graphics& g){
        if(panel&&editor>=0){performancePanel(g);return;}
        if(editor<0)return;auto& t=engine.session.tracks[size_t(editor)];auto p=look.palette;g.setColour(p.deck());g.fillRect(editBounds);g.setColour(p.ink());g.drawRect(editBounds,2);g.setFont(mono(14));
        g.drawText(String(editor+1).paddedLeft('0',2)+(t.kind==2?"  DRUM ROLL":"  PIANO ROLL"),18,editBounds.getY()+7,152,30,Justification::centredLeft);
        g.setFont(mono(12));g.drawText("VEL "+String(int(velocity.getValue())),velocity.getX()-68,velocity.getY(),60,30,Justification::centredRight);
        g.drawText(t.kind==2?String::fromUTF8("DRAG TO MOVE  ·  SHIFT-CLICK TO SELECT  ·  DRAG EMPTY TO PAINT  ·  ALT DRAG TO FINE-TUNE"):String::fromUTF8("CLICK TO DRAW OR SELECT  ·  DRAG TO MOVE  ·  DRAG RIGHT EDGE TO RESIZE  ·  DELETE TO REMOVE"),20,editBounds.getBottom()-22,getWidth()-40,20,Justification::centredLeft);
        auto gr=gridRect();g.setColour(p.surface());g.fillRect(gr);auto rh=float(gr.getHeight())/rollRows();const char* drums[]={"KICK","SNARE","CLAP","HAT","OPEN HAT","TOM LOW","TOM HIGH","CRASH"};
        const char* names[]={"C","C#","D","D#","E","F","F#","G","G#","A","A#","B"};
        g.setFont(FontOptions(10));for(int j=0;j<rollRows();++j){float y=gr.getY()+j*rh;int key=highest-j;if(t.kind==1&&black(key)){g.setColour(p.ink().withAlpha(.10f));g.fillRect(gr.getX(),int(y),gr.getWidth(),int(rh));}String label=t.kind==2?String(drums[j]):String(names[key%12])+String(key/12-1);g.setColour(p.ink());g.drawText(label,gr.getX()-74,int(y),69,int(rh),Justification::centredRight);g.setColour(p.ink().withAlpha(.19f));g.drawHorizontalLine(int(y),float(gr.getX()),float(gr.getRight()));}
        auto dur=rollDuration();auto step=scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm);
        for(double at=std::ceil(scrollTime/step)*step;at<scrollTime+dur;at+=step){
            float x=gr.getX()+float((at-scrollTime)/dur)*gr.getWidth();g.setColour(p.ink().withAlpha(.18f));g.drawVerticalLine(int(x),float(gr.getY()),float(gr.getBottom()));
        }
        double bar=60.*engine.session.beats/engine.session.bpm;
        for(int i=int(std::ceil(scrollTime/bar));i*bar<scrollTime+dur;++i){
            int x=gr.getX()+roundToInt((i*bar-scrollTime)/dur*gr.getWidth());
            g.setColour(p.ink());g.drawText(String(i+1),x+4,gr.getY()-19,40,18,Justification::centredLeft);g.fillRect(x,gr.getY()-18,2,gr.getHeight()+18);
        }
        Graphics::ScopedSaveState clip(g);g.reduceClipRegion(gr);
        for(size_t i=0;i<t.notes.size();++i){auto& n=t.notes[i];if(rowAt(n.key)<0||rowAt(n.key)>=rollRows())continue;g.setColour(int(i)==activeNote?rgb(0xffd166):rgb(0x3b82f6));g.fillRoundedRectangle(noteRect(n),3);g.setColour(p.ink());g.drawRoundedRectangle(noteRect(n),3,1);}
        double cursor;{const ScopedLock guard(engine.lock);cursor=engine.pos/rate;}
        g.setColour(rgb(0xff4d4d));g.fillRect(gr.getX()+roundToInt((cursor-scrollTime)/dur*gr.getWidth()),gr.getY(),2,gr.getHeight());
    }
public:
    MainView(bool testing=false){
        auto window=[this]{return findParentComponentOfClass<DocumentWindow>();};
        button(closeKey,[window]{if(auto* w=window())w->closeButtonPressed();});
        button(minKey,[window]{if(auto* w=window())w->setMinimised(true);});
        button(maxKey,[window]{if(auto* w=window())w->setFullScreen(!w->isFullScreen());});
        int i=0;unsigned lights[]={0xff6b6b,0xffd166,0x4ecdc4};
        for(auto* b:{&closeKey,&minKey,&maxKey}){b->setComponentID("lamp");b->setColour(TextButton::buttonColourId,rgb(lights[i++]));}
        button(gear,[this]{preferences.show();});
        button(tempo,[this]{tempoPanel.show();});
        gear.setComponentID("gear");tempo.setComponentID("tempo");tempo.setColour(TextButton::buttonColourId,rgb(0x4ade80));gear.setColour(TextButton::buttonColourId,Colours::white);
        add.setComponentID("slot");rec.setComponentID("rec");play.setComponentID("play");save.setComponentID("blue");exportBtn.setComponentID("blue");

        setLookAndFeel(&look);setWantsKeyboardFocus(true);formats.registerBasicFormats();
        addAndMakeVisible(project);project.setEditable(true);project.setFont(mono(23));project.onTextChange=[this]{engine.session.name=project.getText();};
        addAndMakeVisible(status);status.setFont(FontOptions(12));addChildComponent(clock);clock.setFont(mono(36));clock.setJustificationType(Justification::centred);
        button(add,[this]{chooseTrack();});button(import,[this]{pick("Import audio","*.wav;*.mp3;*.aiff;*.flac;*.ogg",FileBrowserComponent::openMode|FileBrowserComponent::canSelectFiles,[this](File f){chooseTrack({f.getFullPathName()});});});
        button(open,[this]{pick("Open Scratch project","*.scratch",FileBrowserComponent::openMode|FileBrowserComponent::canSelectFiles,[this](File f){openProject(f);});});
        button(save,[this]{saveProject();});button(exportBtn,[this]{exportAudio();});
        button(settings,[this]{preferences.show();});
        button(theme,[this]{look.palette.dark=!look.palette.dark;theme.setButtonText(look.palette.dark?"LIGHT":"DARK");colours();});
        button(rewind,[this]{if(!engine.recording){const ScopedLock g(engine.lock);engine.pos=0;}});button(play,[this]{togglePlay();});button(rec,[this]{toggleRec();});button(synthBtn,[this]{instrument(1);});button(drumsBtn,[this]{instrument(2);});button(tune,[this]{tuningMenu();});button(undo,[this]{undoChange();});
        button(click,[this]{const ScopedLock g(engine.lock);engine.session.click=click.getToggleState();});click.setClickingTogglesState(true);button(quant,[this]{showQuantize();});button(revert,[this]{quantizeSelection(-1,false);});initRoll();
        addAndMakeVisible(bpm);for(int n=40;n<=240;++n)bpm.addItem(String(n)+" BPM",n);bpm.onChange=[this]{const ScopedLock g(engine.lock);engine.session.bpm=bpm.getSelectedId();repaint();};
        addAndMakeVisible(metre);metre.addItem("3/4",3);metre.addItem("4/4",4);metre.onChange=[this]{const ScopedLock g(engine.lock);engine.session.beats=metre.getSelectedId();repaint();};
        addAndMakeVisible(gridBox);StringArray grids{"1/4","1/8","1/16","1/32","1/4T","1/8T","1/16T"};for(auto& name:grids)name="SNAP "+name;gridBox.addItemList(grids,1);gridBox.setSelectedId(3);gridBox.onChange=[this]{repaint();};
        addAndMakeVisible(wave);wave.addItemList({"SINE","SAW","SQUARE","TRIANGLE"},1);wave.setSelectedId(1);wave.onChange=[this]{if(editor>=0&&engine.session.tracks[size_t(editor)].kind==1){checkpoint();auto& track=engine.session.tracks[size_t(editor)];track.patch.waves[0]=track.wave=wave.getSelectedId()-1;rerender(editor);}};
        addAndMakeVisible(viewport);viewport.setViewedComponent(&laneList,false);viewport.setScrollBarsShown(true,false);
        for(Component* item:std::array<Component*,8>{&settings,&theme,&import,&open,&undo,&click,&bpm,&metre})item->setVisible(false);
        addChildComponent(choice);addChildComponent(tuning);addChildComponent(exports);addChildComponent(tempoPanel);addChildComponent(preferences);clock.setText("00:00.0",dontSendNotification);laneList.addAndMakeVisible(add);sync();colours();setSize(1028,780);if(testing)return;auto err=engine.initialise();preferences.load();msg(err.isEmpty()?"made by howldev":err);startTimerHz(20);
    }
    bool clickChecks(const File& dir){
        auto log=dir.getChildFile("checks.txt");
        auto test=[&](bool ok,String name){log.appendText((ok?"PASS click ":"FAIL click ")+name+"\n");return ok;};
        setBounds(0,0,1028,760);addToDesktop(ComponentPeer::windowIsTemporary);setVisible(true);toFront(true);
        auto* peer=getPeer();if(!peer)return false;
        int64 stamp=Time::currentTimeMillis();
        auto tap=[&](int x,int y){
            Point<float> at(float(x)+.5f,float(y)+.5f);
            stamp+=550;
            for(int flags:{0,int(ModifierKeys::leftButtonModifier),0})
                peer->handleMouseEvent(MouseInputSource::InputSourceType::mouse,at,ModifierKeys(flags),0,0,++stamp);
        };
        auto press=[&](Component& target){auto centre=getLocalPoint(&target,target.getLocalBounds().getCentre());tap(centre.x,centre.y);};
        auto snap=[&](String filename){
            auto img=createComponentSnapshot(getLocalBounds());auto file=dir.getChildFile(filename+".png");file.deleteFile();
            auto out=file.createOutputStream();return out&&PNGImageFormat().writeImageToStream(img,*out);
        };
        int cx=getWidth()/2,cy=getHeight()/2;
        for(bool dark:{false,true}){
            look.palette.dark=dark;colours();press(add);
            if(!test(choice.isVisible()&&snap(dark?"add-dark":"add-light"),"open Add Track "+String(dark?"dark":"light")))return false;
            tap(cx+186,cy-58);
            if(!test(!choice.isVisible()&&rows.empty(),"cancel leaves session empty"))return false;
        }
        press(add);press(rec);if(!test(choice.isVisible()&&rows.empty(),"modal blocks background record"))return false;
        choice.keyPressed(KeyPress(KeyPress::escapeKey));
        if(!test(!choice.isVisible(),"Escape dismisses sheet"))return false;
        press(add);tap(cx-144,cy+24);
        if(!test(rows.size()==1&&engine.armed==0&&panel&&editor==0&&engine.session.tracks[0].kind==1,"synth tile opens armed synth"))return false;
        bool separated=true;
        for(int i=0;i<23;i++){
            for(int j=0;j<i;j++)separated &= dialCentre(i).getDistanceFrom(dialCentre(j))>=38;
            if(i>=11&&i<15)separated &= Rectangle<int>(16,editBounds.getY()+152,214,81).contains(dialCentre(i));
        }
        if(!test(separated,"filter dials in filter tile and no overlapping dials"))return false;
        if(!test(snap("synth"),"synth panel screenshot"))return false;
        for(int n=0;n<4;++n){tap(110+58*n,editBounds.getY()+24);if(!test(engine.session.tracks[0].patch.preset==n,String(presetNames[n])+" patch"))return false;}
        tap(108,editBounds.getY()+23);
        if(!test(engine.session.tracks[0].wave==1,"saw waveform"))return false;
        auto piano=pianoKey(0);tap(piano.getCentreX(),piano.getBottom()-5);
        if(!test(engine.synthEngine.voices[0].key==48,"piano key"))return false;
        press(synthBtn);if(!test(editor<0,"close synth"))return false;
        press(add);tap(cx,cy+24);
        if(!test(rows.size()==2&&engine.armed==1&&panel&&editor==1&&engine.session.tracks[1].kind==2,"drum tile opens armed drum"))return false;
        if(!test(snap("drums"),"drums panel screenshot"))return false;
        auto cell=pad(0,0).getCentre();tap(cell.x,cell.y);
        if(!test(engine.session.tracks[1].pattern[0][0]==1&&engine.session.tracks[1].notes.empty(),"set step apart from recorded notes"))return false;
        tap(cell.x,cell.y);if(!test(!engine.session.tracks[1].pattern[0][0],"erase drum step"))return false;
        auto drumPad=pad(1,-1).getCentre();tap(drumPad.x,drumPad.y);
        if(!test(engine.drumEngine.voices[1].age==0,"snare pad"))return false;
        tap(cell.x,cell.y);tap(getWidth()-107,editBounds.getY()+24);
        if(!test(!engine.session.tracks[1].pattern[0][0],"clear pattern"))return false;
        press(drumsBtn);if(!test(editor<0,"close drums"))return false;
        press(add);tap(cx+144,cy+24);
        if(!test(rows.size()==3&&engine.armed==2&&editor<0&&engine.session.tracks[2].kind==0,"audio tile arms audio"))return false;
        auto lane=[&](int row,int column){
            viewport.setViewPosition(0,row*rowHeight);
            auto* item=rows[size_t(row)].get();
            auto at=getLocalPoint(item,Point<int>(item->getWidth()-244+52*column,50));tap(at.x,at.y);
        };
        lane(2,0);if(!test(engine.armed==-1,"disarm"))return false;
        lane(2,0);if(!test(engine.armed==2,"arm audio"))return false;
        lane(2,1);if(!test(engine.session.tracks[2].monitor,"input monitor"))return false;
        lane(2,2);if(!test(engine.session.tracks[2].mute,"mute"))return false;
        lane(2,3);if(!test(engine.session.tracks[2].solo,"solo"))return false;
        lane(2,1);lane(2,2);lane(2,3);
        if(!test(!engine.session.tracks[2].monitor&&!engine.session.tracks[2].mute&&!engine.session.tracks[2].solo,"reset row switches"))return false;
        lane(0,0);if(!test(editor==0&&panel,"arming synth reopens instrument"))return false;
        lane(0,1);if(!test(editor==0&&!panel,"open piano roll"))return false;
        auto gr=gridRect();tap(gr.getX()+20,gr.getCentreY());
        if(!test(engine.session.tracks[0].notes.size()==1,"draw piano note"))return false;
        press(more);press(follow);
        if(!test(rollWidth==30&&!follow.getToggleState()&&snap("piano"),"zoom and disable follow"))return false;
        press(less);press(velocity);updateRoll();press(eraseNote);
        if(!test(engine.session.tracks[0].notes.empty(),"delete selected note"))return false;
        updateRoll();press(undoRoll);if(!test(engine.session.tracks[0].notes.size()==1,"undo note deletion"))return false;
        engine.session.tracks[0].notes.front().start=.37;press(quant);
        if(!test(PopupMenu::dismissAllActiveMenus(),"quantize menu"))return false;
        quantizeSelection(2,false);updateRoll();
        if(!test(engine.session.tracks[0].notes.front().start!=.37,"quantize note"))return false;
        press(revert);if(!test(engine.session.tracks[0].notes.front().start==.37,"revert quantization"))return false;
        press(exitRoll);lane(1,1);
        if(!test(validRoll()&&rollRows()==8,"open drum roll"))return false;
        auto beat=gridRect().getTopLeft().translated(10,8);tap(beat.x,beat.y);
        if(!test(engine.session.tracks[1].notes.size()==1&&snap("drum-roll"),"draw drum roll hit"))return false;
        tap(beat.x,beat.y);if(!test(engine.session.tracks[1].notes.empty(),"tap drum roll hit to erase"))return false;
        press(undoRoll);updateRoll();press(eraseNote);
        if(!test(engine.session.tracks[1].notes.empty(),"clear drum roll"))return false;
        press(exitRoll);press(play);if(!test(engine.playing,"play"))return false;
        press(play);if(!test(!engine.playing,"pause"))return false;
        tap(201,144);if(!test(engine.pos>0,"scrub timeline"))return false;
        press(rewind);if(!test(engine.pos==0,"rewind"))return false;
        auto path=dir.getChildFile("mix.wav").getFullPathName();
        filesDropped({path},0,0);if(!test(choice.isVisible()&&snap("import-dark"),"audio drop prompts"))return false;
        tap(cx+186,cy-54);if(!test(rows.size()==3&&!choice.isVisible(),"cancel import"))return false;
        filesDropped({path},0,0);tap(cx,cy+44);
        if(!test(rows.size()==4&&!choice.isVisible()&&engine.session.tracks.back().audio.size()==48000,"confirm audio import"))return false;
        timerCallback();
        current=dir.getChildFile("clicked.scratch");press(save);Session restored;if(!test(loadArchive(current,restored)&&restored.tracks.size()==4&&restored.tracks[0].patch.v==engine.session.tracks[0].patch.v,"save and reopen patch"))return false;
        auto& vocal=engine.session.tracks.back();auto dry=vocal.audio;
        press(tune);if(!test(tuning.isVisible()&&snap("tune"),"open recorded Auto Tune"))return false;
        press(tuning.strength);press(tuning.apply);
        if(!test(vocal.tuned&&vocal.tuneStrength>=49&&vocal.tuneStrength<=51&&vocal.wet.size()==dry.size()&&dry==vocal.audio,"apply preserves original"))return false;
        vocal.monitor=true;engine.resetInput(3);press(tune);press(tuning.preview);
        if(!test(!engine.effects[3]&&snap("monitor"),"preview off"))return false;
        press(tuning.cancel);if(!test(engine.effects[3]!=nullptr&&vocal.tuned,"cancel restores monitor"))return false;
        press(tune);press(tuning.bypass);if(!test(!vocal.tuned&&!engine.effects[3]&&vocal.wet.empty()&&vocal.audio==dry,"bypass restores dry"))return false;
        vocal.monitor=false;
        exports.testFolder=dir.getChildFile("click-export");exports.testFolder.createDirectory();
        engine.session.name="SUNSHINE DEMO";engine.session.bpm=96;engine.session.hasTempo=true;engine.armed=3;editor=-1;vocal.mute=true;
        press(exportBtn);if(!test(exports.isVisible()&&snap("export"),"open full session export"))return false;
        press(exports.single);press(exports.mp3);
        if(!test(exports.target.getSelectedId()==4&&exports.mp3.getToggleState()&&snap("selected"),"selected track and MP3"))return false;
        press(exports.save);
        auto stem=exports.testFolder.getChildFile("SUNSHINE_DEMO_96bpm_Layer4.mp3");
        std::unique_ptr<AudioFormatReader> singleFile(formats.createReaderFor(stem));
        if(!test(singleFile&&singleFile->numChannels==1&&singleFile->lengthInSamples>=47000,"export selected muted mono MP3"))return false;
        press(exports.wav);press(exports.save);
        auto monoFile=stem.withFileExtension("wav");std::unique_ptr<AudioFormatReader> monoReader(formats.createReaderFor(monoFile));
        MemoryBlock data;monoFile.loadFileAsData(data);std::string bytes(static_cast<const char*>(data.getData()),data.getSize());
        if(!test(monoReader&&monoReader->numChannels==1&&monoReader->lengthInSamples==48000&&bytes.find("acid")!=std::string::npos&&bytes.find("TBPM")!=std::string::npos,"mono WAV with tempo metadata"))return false;
        monoReader.reset();press(exports.dismiss);vocal.mute=false;press(exportBtn);press(exports.save);
        if(!test(exports.testFolder.getChildFile("Full_Mix.wav").existsAsFile(),"full session mix"))return false;
        tap(10,10);if(!test(!exports.isVisible(),"click outside export"))return false;
        press(tempo);press(tempoPanel.clear);press(tempoPanel.three);
        if(!test(!engine.session.hasTempo&&engine.session.beats==3&&snap("tempo"),"clear tempo and set 3/4"))return false;
        press(tempoPanel.plus);press(tempoPanel.metronome);
        if(!test(engine.session.bpm==100&&engine.session.hasTempo&&engine.session.click,"nudge empty tempo and toggle click"))return false;
        press(tempoPanel.minus);press(tempoPanel.four);press(tempoPanel.tap);tempoPanel.tapAt(1.e12);tempoPanel.tapAt(1.e12+500);
        if(!test(engine.session.bpm==120&&engine.session.beats==4,"tap tempo interval and meter"))return false;
        tap(10,10);
        press(gear);press(preferences.light);
        if(!test(preferences.isVisible()&&!look.palette.dark&&snap("settings-light"),"settings light appearance"))return false;
        press(preferences.system);if(!test(look.palette.dark==Desktop::getInstance().isDarkModeActive(),"system appearance"))return false;
        press(preferences.dark);if(!test(look.palette.dark&&snap("settings-dark"),"dark appearance"))return false;
        press(preferences.dismiss);if(!test(!preferences.isVisible(),"settings close"))return false;
        press(rec);if(!test(!engine.recording&&status.getText().contains("audio settings"),"record without device reports error"))return false;
        setVisible(false);removeFromDesktop();return true;
    }
    bool verify(File dir){
        auto log=dir.getChildFile("checks.txt");
        auto check=[&](bool ok,const String& name){log.appendText((ok?"PASS ":"FAIL ")+name+"\n");return ok;};
        auto mac=dir.getChildFile("mac.scratch");
        if(mac.existsAsFile()){
            Session reference;
            if(!check(loadArchive(mac,reference)&&reference.tracks.size()==3&&reference.bpm==96&&reference.beats==3&&
                reference.tracks[0].kind==1&&std::equal(reference.tracks[0].patch.v.begin(),reference.tracks[0].patch.v.end(),Patch::factory(1).v.begin(),[](double x,double y){return std::abs(x-y)<1.e-10;})&&
                reference.tracks[1].kind==2&&reference.tracks[1].mute&&reference.tracks[2].tuned&&
                reference.tracks[2].audio==std::vector<float>{0,.25f,.5f},"decode Mac synth, drums and tuned take"))return false;
            if(!check(saveArchive(dir.getChildFile("windows.scratch"),reference),"return Mac project for Swift decoder"))return false;
        }
        engine.session.tracks.emplace_back();engine.armed=0;
        auto& t=engine.session.tracks.front();
        float left[256]{},right[256]{},input[256]{};
        const float* in[]={input};float* out[]={left,right};
        auto process=[&](int count){engine.audioDeviceIOCallbackWithContext(in,1,out,2,count,AudioIODeviceCallbackContext{});};
        float extra[256]{};input[0]=.8f;extra[0]=-.2f;const float* pair[]={input,extra};
        engine.mixInputs=true;t.monitor=true;t.pan=-1;
        engine.audioDeviceIOCallbackWithContext(pair,2,out,2,1,AudioIODeviceCallbackContext{});
        if(!check(std::abs(left[0]-.195f)<.00001f,"inputs 1 and 2 mono mix"))return false;
        engine.audioDeviceIOCallbackWithContext(in,1,out,2,1,AudioIODeviceCallbackContext{});
        if(!check(std::abs(left[0]-.52f)<.00001f,"single input fallback"))return false;
        engine.mixInputs=false;t.pan=0;t.monitor=false;
        engine.session.click=true;engine.session.hasTempo=true;engine.playing=engine.recording=true;engine.instrumentCapture=true;
        process(256);if(!check(left[0]==.3f&&left[17]<0,"accented click with 1600 Hz square wave"))return false;
        engine.pos=rate*.6;process(256);if(!check(left[17]>0,"1100 Hz regular click"))return false;
        engine.session.click=engine.session.hasTempo=engine.playing=engine.recording=engine.instrumentCapture=false;engine.pos=0;
        for(int sr:{44100,48000,96000}){
            engine.deviceRate=sr;t.monitor=true;engine.inputEffect(0,true,0,0,85);
            if(!check(engine.beginCapture(2),"arm "+String(sr)))return false;
            for(int i=0;i<sr;i+=256){for(int j=0;j<256;++j)input[j]=float(.5*std::sin(2*pi*445*(i+j)/sr));process(std::min(256,sr-i));}
            if(!check(engine.written==size_t(sr)&&engine.peak.load()>.4f&&FloatVectorOperations::findMaximum(left,128)>.1f,"continuous capture and monitored signal"))return false;
            engine.finish();if(!check(t.audio.size()==48000&&std::abs(t.audio[12000]-.5f)<.002f,"dry take at project sample rate"))return false;
            auto before=t.audio;engine.beginCapture(1);engine.finish();if(!check(before==t.audio,"empty capture preserves take"))return false;
        }
        engine.deviceRate=48000;engine.inputEffect(0,false,0,0,85);
        auto backup=t.audio;engine.beginCapture(1);engine.audioDeviceIOCallbackWithContext(nullptr,0,out,2,256,AudioIODeviceCallbackContext{});engine.finish();
        if(!check(engine.full&&t.audio==backup,"input disconnect preserves previous take"))return false;
        engine.full=false;t.monitor=false;t.pan=-1;engine.playing=true;engine.pos=0;process(256);
        if(!check(left[10]==t.audio[10]&&right[10]==0,"playback and hard left pan"))return false;
        t.mute=true;process(256);if(!check(left[10]==0&&right[10]==0,"mute"))return false;
        t.mute=false;t.pan=0;engine.playing=false;engine.pos=0;
        engine.session.tracks.emplace_back();
        auto& second=engine.session.tracks[1];second.audio.assign(48000,.25f);second.solo=true;second.pan=1;
        engine.playing=true;process(256);
        if(!check(std::abs(left[10])<1e-5f&&right[10]==.25f,"solo isolates second track"))return false;
        second.mute=true;process(256);
        if(!check(left[10]==0&&right[10]==.25f,"solo overrides mute during playback"))return false;
        engine.playing=false;engine.pos=0;engine.session.tracks.pop_back();
        auto projectFile=dir.getChildFile("test.scratch");Session copy;
        if(!check(saveArchive(projectFile,engine.session)&&loadArchive(projectFile,copy)&&copy.tracks.size()==1&&copy.tracks[0].audio==engine.session.tracks.front().audio,"project round trip"))return false;
        auto truncated=dir.getChildFile("truncated.scratch");MemoryBlock raw;projectFile.loadFileAsData(raw);truncated.replaceWithData(raw.getData(),raw.getSize()-1);Session invalid;
        if(!check(!loadArchive(truncated,invalid),"reject incomplete project"))return false;
        copy.tracks[0].pan=.4f;
        auto wav=dir.getChildFile("mix.wav");if(!check(writeMix(wav,copy,-1,48000),"WAV export"))return false;
        std::unique_ptr<AudioFormatReader> reader(formats.createReaderFor(wav));
        if(!check(reader&&reader->numChannels==2&&reader->bitsPerSample==24&&reader->lengthInSamples==48000,"stereo WAV format"))return false;
        auto mp3=dir.getChildFile("mix.mp3");
        if(!check(writeMix(mp3,copy,-1,48000)&&mp3.getSize()>39000,"320 kbps MP3 export"))return false;
        std::unique_ptr<AudioFormatReader> decoded(formats.createReaderFor(mp3));
        if(!check(decoded&&decoded->sampleRate==48000&&decoded->numChannels==2&&decoded->lengthInSamples>=47000,"MP3 decode"))return false;
        loadAudio(wav);if(!check(engine.session.tracks.size()==2&&engine.session.tracks[1].audio.size()==48000,"WAV reimport"))return false;
        undoChange();if(!check(engine.session.tracks.size()==1,"undo import"))return false;
        engine.session.tracks.clear();engine.armed=-1;addTrack(2);auto& drumTrack=engine.session.tracks.back();drumTrack.name="DRUM";drumTrack.colour=2;drumTrack.notes={{0,2,.06,.9},{1,3,.06,.8}};rerender(0);
        if(!check(engine.length()>144000,"drum render"))return false;
        panelClick(pad(2,0).getCentre(),false);panelClick(pad(2,1).getCentre(),true);
        if(!check(hitIndex(drumTrack,2,0)>=0&&hitIndex(drumTrack,2,1)>=0,"paint drum steps"))return false;
        panelClick(pad(2,0).getCentre(),false);panelClick(pad(2,1).getCentre(),true);
        if(!check(hitIndex(drumTrack,2,0)<0&&hitIndex(drumTrack,2,1)<0,"erase drum steps"))return false;
        if(!check(drumTrack.notes.size()==2,"paint and erase keep recorded hits"))return false;
        drumTrack.pattern[0][0]=1;drumTrack.pattern[1][1]=2;drumTrack.pattern[2][15]=1;
        drumTrack.kit.swing=.6;engine.configure(drumTrack);engine.session.beats=3;
        if(!engine.startInstrument())return false;
        for(int i=0;i<400;i++)process(256);
        engine.finish();
        if(!check(drumTrack.notes.size()==4&&drumTrack.notes[0].start==0&&std::abs(drumTrack.notes[1].start-.18)<1.e-6&&drumTrack.notes[1].velocity==1.&&std::abs(drumTrack.notes[2].start-1.8)<1.e-6,"3/4 loop records swing, accents and repeated downbeat"))return false;
        Session patternCopy;auto savedPattern=dir.getChildFile("drums.scratch");
        if(!check(saveArchive(savedPattern,engine.session)&&loadArchive(savedPattern,patternCopy)&&patternCopy.tracks[0].pattern==drumTrack.pattern,"all 16 pattern cells retained in 3/4"))return false;
        engine.session.beats=4;
        engine.armed=-1;editor=-1;engine.session.name="SUNSHINE_DEMO_01";engine.session.bpm=100;engine.session.hasTempo=true;sync();setSize(1028,1010);rebuild();timerCallback();
        for(bool dark:{false,true}){look.palette.dark=dark;colours();auto img=createComponentSnapshot(getLocalBounds());auto stream=dir.getChildFile(dark?"dark.png":"light.png").createOutputStream();if(!check(stream&&PNGImageFormat().writeImageToStream(img,*stream),"render dashboard"))return false;}
        addTrack(1);if(!engine.startInstrument())return false;engine.hit(60,1,0);process(256);engine.finish();
        if(!check(engine.session.tracks.back().notes.size()==1&&!engine.session.tracks.back().audio.empty(),"instrument recording"))return false;
        engine.session.tracks.back().notes={{60,.37,.5,.8}};quantizeAll(false);quantizeAll(true);
        return check(engine.session.tracks.back().notes.front().start==.37&&!engine.session.tracks.back().audio.empty(),"synth render and reversible quantization");
    }
    ~MainView()override{stopTimer();setLookAndFeel(nullptr);}
    void resized()override{
        choice.setBounds(getLocalBounds());tuning.setBounds(getLocalBounds());exports.setBounds(getLocalBounds());tempoPanel.setBounds(getLocalBounds());preferences.setBounds(getLocalBounds());auto r=getLocalBounds();int w=getWidth();r.removeFromTop(164);
        closeKey.setBounds(13,4,15,15);minKey.setBounds(34,4,15,15);maxKey.setBounds(55,4,15,15);gear.setBounds(w-33,0,26,25);
        project.setBounds(11,51,std::min(300,w-670),38);clock.setBounds(w-475,49,144,43);tempo.setBounds(w-327,53,83,36);
        save.setBounds(w-216,47,96,48);exportBtn.setBounds(w-110,47,96,48);
        auto footer=r.removeFromBottom(26);status.setBounds(footer.reduced(12,0));status.setJustificationType(Justification::centred);
        transport=r.removeFromBottom(156);int x=(w-886)/2;
        for(auto* b:{&synthBtn,&drumsBtn,&tune,&rewind,&play,&rec}){
            int width=b==&rec?210:b==&play?180:b==&rewind?96:108;
            b->setBounds(x,transport.getY()+(b==&rec?38:57),width,b==&rec?84:65);x+=width+15;
        }
        {const ScopedLock guard(engine.lock);
            int next=editor>=0&&panel&&engine.session.tracks[size_t(editor)].kind==2?editor:-1;
            if(engine.liveDrums!=next)engine.currentStep.store(-1);
            engine.liveDrums=next;
        }
        if(editor>=0)engine.configure(engine.session.tracks[size_t(editor)]);bool editing=editor>=0&&!panel;
        synthBtn.setToggleState(editor>=0&&panel&&engine.session.tracks[size_t(editor)].kind==1,dontSendNotification);
        drumsBtn.setToggleState(editor>=0&&panel&&engine.session.tracks[size_t(editor)].kind==2,dontSendNotification);
        editBounds={};if(editor>=0&&panel)editBounds=r.removeFromBottom(std::min(330,std::max(0,r.getHeight()-40)));
        if(editing)editBounds=r.removeFromBottom(std::min(rollRows()==8?222:256,r.getHeight()-40));
        layoutRoll(editing);
        viewport.setBounds(r.reduced(11,0));int listWidth=std::max(1,viewport.getWidth()-(int(rows.size())*rowHeight+100>viewport.getHeight()?16:0));
        laneList.setSize(listWidth,std::max(viewport.getHeight(),int(rows.size())*rowHeight+100));
        for(int i=0;i<int(rows.size());++i)rows[size_t(i)]->setBounds(0,i*rowHeight,listWidth,rowHeight);
        add.setBounds(1,int(rows.size())*rowHeight,listWidth-5,76);
    }
    void paint(Graphics& g)override{
        auto p=look.palette;int w=getWidth();g.fillAll(p.background());
        g.setColour(p.ink());for(int y=2;y<31;y+=4)g.fillRect(0,y,w,1);
        auto badge=[&](int x,int width){g.setColour(p.surface());g.fillRoundedRectangle(float(x),1,float(width),21,6);g.setColour(p.ink());g.drawRoundedRectangle(float(x),1,float(width),21,6,2);};
        badge(6,70);badge(w/2-51,102);g.setFont(mono(16));g.drawText("SCRATCH",0,0,w,22,Justification::centred);
        g.setColour(rgb(p.dark?0x2a2523:0xfffdf8));g.fillRect(0,30,w,80);
        g.setColour(p.ink());g.fillRect(0,29,w,3);g.fillRect(0,107,w,3);
        g.setColour(p.ink().withAlpha(.2f));g.fillRect(12,85,project.getWidth(),2);
        g.setColour(rgb(0x18181b));g.fillRoundedRectangle(float(w-595),49,363,46,12);
        g.setColour(engine.recording?rgb(0xff4d4d):p.ink());g.drawRoundedRectangle(float(w-595),49,363,46,12,3);
        timeDisplay(g);
        for(int k=0;k<2;++k){
            float level=k?engine.outputPeak.load():engine.peak.load();
            float db=20*std::log10(std::max(.001f,level));int y=59+k*14;
            g.setColour(rgb(0x4ade80));g.setFont(mono(10));g.drawText(k?"OUT":"IN",w-585,y,20,10,Justification::centredLeft);
            for(int j=0;j<20;++j){g.setColour(rgb(db>(j-20)*3?(j==19&&level>=1?0xff4d4d:j>=18?0xffd166:0x4ade80):0x23352b));g.fillRect(w-563+j*4,y,3,9);}
        }
        g.setFont(mono(12));g.setColour(p.ink().withAlpha(.6f));g.drawText("TIME",27,125,80,30,Justification::centredLeft);
        int width=std::max(1,laneList.getWidth()-467);auto d=engine.duration();
        for(int i=0;i<=int(d);i+=std::max(1,int(d/32))){int x=195+roundToInt(i*width/d);g.fillRect(x,147,2,7);if(i%4==0)g.drawText(String(i)+"s",x,122,42,16,Justification::centredLeft);}
        g.setColour(rgb(0xff4d4d));double bar=60.*engine.session.beats/engine.session.bpm;
        for(int i=0;engine.session.hasTempo&&i*bar<d;i+=std::max(1,int(d/bar/20))){int x=195+roundToInt(i*bar*width/d);g.fillRect(x,138,2,16);g.drawText(String(i+1),x+4,136,35,16,Justification::centredLeft);}
        int top=transport.getY();g.setColour(p.deck());g.fillRect(0,top,w,getHeight()-top);g.setColour(p.ink());g.fillRect(0,top,w,3);
        g.setFont(mono(12));g.setColour(p.ink().withAlpha(.65f));String armed=engine.armed<0?String("NONE"):engine.session.tracks[size_t(engine.armed)].name;
        g.drawText("ARMED  "+armed+"    INPUT  MIC",32,top+9,w/2-40,22,Justification::centredLeft);g.drawText("SPACE STOPS   1-9 ARM   CTRL+Z UNDO",w/2,top+9,w/2-32,22,Justification::centredRight);
        for(int x:{10,w-10})g.drawEllipse(float(x-4),float(top+16),8,8,2);
        const char* hints[]={"TAB","F2","AUDIO","ENTER","SPACE","R"};int n=0;
        for(auto* b:{&synthBtn,&drumsBtn,&tune,&rewind,&play,&rec})g.drawText(hints[n++],b->getX(),top+127,b->getWidth(),19,Justification::centred);
        g.fillRect(0,top+155,w,1);drawRoll(g);
    }
    void timeDisplay(Graphics& g){
        // The 4 px digit cells are the original Mac TimecodeView bitmaps.
        static const int glyphs[12][7]={
            {14,17,19,21,25,17,14},
            {4,12,4,4,4,4,14},
            {14,17,1,2,4,8,31},
            {30,1,1,14,1,1,30},
            {2,6,10,18,31,2,2},
            {31,16,30,1,1,17,14},
            {6,8,16,30,17,17,14},
            {31,1,2,4,8,8,8},
            {14,17,17,14,17,17,14},
            {14,17,17,15,1,2,12},
            {0,0,1,0,1,0,0},
            {0,0,0,0,0,0,1}
        };
        int x=getWidth()-471;
        for(auto c:clock.getText()){
            int k=c==':'?10:c=='.'?11:int(c-'0');if(k<0||k>11)continue;
            int width=k<10?5:1;
            for(int y=0;y<7;++y)for(int j=0;j<width;++j){
                bool lit=(glyphs[k][y]&(1<<(width-j-1)))!=0;
                g.setColour(rgb(0x4ade80).withAlpha(lit?1.f:.08f));g.fillRect(x+j*4,57+y*4,4,4);
            }
            x+=(width+1)*4;
        }
    }
    void paintOverChildren(Graphics& g)override{
        if(preferences.isVisible()||tempoPanel.isVisible()||exports.isVisible()||tuning.isVisible()||choice.isVisible())return;
        double pos;{const ScopedLock lock(engine.lock);pos=engine.pos;}
        float x=195+float(std::min(1.,pos/rate/engine.duration())*(laneList.getWidth()-467));
        g.setColour(rgb(0xff4d4d));g.fillRect(x,126.f,2.f,float(std::max(0,std::min(viewport.getBottom(),164+add.getBottom()+20-viewport.getViewPositionY())-126)));
        Path tip;tip.addTriangle(x-9,116,x+9,116,x,129);g.fillPath(tip);g.setColour(look.palette.ink());g.strokePath(tip,PathStrokeType(2));
    }
    void timerCallback()override{
        double pos;bool playing,recording,full;{const ScopedLock g(engine.lock);pos=engine.pos/rate;playing=engine.playing;recording=engine.recording;full=engine.full;}
        updateRoll();preferences.followSystem();tune.setEnabled(canTune());
        save.setEnabled(!recording&&!rows.empty());exportBtn.setEnabled(!recording&&engine.length()>0);
        repaint();auto secs=int(pos);clock.setText(String::formatted("%02d:%02d.%d",secs/60,secs%60,int(pos*10)%10),dontSendNotification);play.setButtonText(playing&&!recording?"PAUSE":"PLAY");rec.setButtonText(recording?"STOP":"REC");if(recording&&full){stop();msg("Capture stopped at limit or device interruption");}for(auto& row:rows)row->repaint();if(editor>=0)repaint(editBounds);
    }
    bool isInterestedInFileDrag(const StringArray&)override{return true;}
    void filesDropped(const StringArray& paths,int,int)override{if(preferences.isVisible()||tempoPanel.isVisible()||exports.isVisible()||tuning.isVisible()||choice.isVisible()||paths.isEmpty())return;if(paths.size()==1&&File(paths[0]).hasFileExtension("scratch"))openProject(File(paths[0]));else chooseTrack(paths);}
    void releaseKeys(){engine.silenceKeys();downKeys.fill(0);mouseNote=-1;dial=-1;}
    void focusLost(FocusChangeType)override{releaseKeys();}
    bool keyStateChanged(bool down)override{
        if(!down)for(int i=1;i<256;++i)if(downKeys[i]&&!KeyPress::isKeyCurrentlyDown(i)){if(downKeys[i]>0)engine.releaseKey(downKeys[i]-1);downKeys[i]=0;repaint(editBounds);}
        return false;
    }
    bool keyPressed(const KeyPress& k)override{
        if(preferences.isVisible())return preferences.keyPressed(k);
        if(tempoPanel.isVisible())return tempoPanel.keyPressed(k);
        if(exports.isVisible())return exports.keyPressed(k);
        if(tuning.isVisible())return tuning.keyPressed(k);
        if(choice.isVisible())return choice.keyPressed(k);
        auto c=k.getTextCharacter();auto ctrl=k.getModifiers().isCommandDown()||k.getModifiers().isCtrlDown();
        if(ctrl){switch(std::tolower(k.getKeyCode()&127)){case ',':preferences.show();return true;case 'i':import.triggerClick();return true;case 's':saveProject(k.getModifiers().isShiftDown());return true;case 'o':open.triggerClick();return true;case 'e':exportAudio();return true;case 'z':if(validRoll())restoreNotes();else undoChange();return true;}}
        if(k==KeyPress::tabKey){instrument(1);return true;}if(k==KeyPress::F2Key){instrument(2);return true;}if(k==KeyPress::spaceKey){togglePlay();return true;}if(k==KeyPress::returnKey){rewind.triggerClick();return true;}
        if(k==KeyPress::deleteKey&&validRoll()){deleteNote(false);return true;}
        if(k==KeyPress::escapeKey&&editor>=0){releaseKeys();editor=-1;panel=false;resized();repaint();return true;}
        if(c=='r'||c=='R'){toggleRec();return true;}if(c>='0'&&c<='9'&&editingAllowed()){int i=int(c-'1');if(i<int(engine.session.tracks.size()))armTrack(engine.armed==i?-1:i);return true;}
        if(panel&&editor>=0){auto& t=engine.session.tracks[size_t(editor)];if(t.kind==1&&(c=='z'||c=='x')){octave=std::clamp(octave+(c=='z'?-1:1),-5,3);repaint();return true;}String keys=t.kind==2?"asdfghjk":"awsedftgyhujkolp;";int j=keys.indexOfChar(juce_wchar(std::tolower(c<128?int(c):0)));if(j>=0){int code=k.getKeyCode()&255;if(downKeys[code])return true;int note=t.kind==2?j:60+octave*12+j;downKeys[code]=t.kind==1?note+1:-1;engine.hit(note,t.kind,t.wave,true);repaint(editBounds);return true;}}
        return false;
    }
    bool drawing=false,erasing=false,removeDrum=false;
    int strokeRow=0,strokeColumn=0;
    void strokeTo(int row,int column){
        auto& notes=engine.session.tracks[size_t(editor)].notes;
        double unit=scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm);
        int count=std::max({1,std::abs(row-strokeRow),std::abs(column-strokeColumn)});
        for(int i=0;i<=count;i++){
            int pitch=strokeRow+int(std::round(double(i)*(row-strokeRow)/count));
            double time=(strokeColumn+std::round(double(i)*(column-strokeColumn)/count))*unit;
            if(erasing){
                notes.erase(std::remove_if(notes.begin(),notes.end(),[&](auto& n){return n.key==pitch&&n.start<time+unit&&n.start+.86*std::min(unit,15./engine.session.bpm)>time;}),notes.end());
                activeNote=-1;
            }else if(std::none_of(notes.begin(),notes.end(),[&](auto& n){return n.key==pitch&&std::abs(n.start-time)<.5*std::min(unit,15./engine.session.bpm);})){
                notes.push_back({pitch,time,.06,velocity.getValue()/100.});activeNote=int(notes.size())-1;
            }
        }
        strokeRow=row;strokeColumn=column;repaint(editBounds);
    }
    ComponentDragger dragger;
    void mouseDown(const MouseEvent& e)override{
        if(e.y<30){dragger.startDraggingComponent(getTopLevelComponent(),e);return;}
        if(e.y>110&&e.y<164&&!engine.recording){const ScopedLock guard(engine.lock);engine.pos=std::clamp(double(e.x-195)/std::max(1,laneList.getWidth()-467),0.,1.)*engine.duration()*rate;return;}
        grabKeyboardFocus();if(panel&&editor>=0&&editBounds.contains(e.getPosition())){paintMode=-1;dial=-1;panelClick(e.getPosition(),false);if(dial>=0&&e.getNumberOfClicks()>1){Track defaults;defaults.patch=Patch::factory(3);changeDial(engine.session.tracks[size_t(editor)],param(defaults,dial));}return;}if(editor<0||!gridRect().contains(e.getPosition())||!editingAllowed())return;
        auto& t=engine.session.tracks[size_t(editor)];activeNote=-1;drawing=removeDrum=false;
        erasing=t.kind==2&&(e.mods.isCtrlDown()||e.mods.isRightButtonDown());
        strokeRow=keyAt(e.y);strokeColumn=int(timeAt(e.x)/scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm));
        if(erasing){rollCheckpoint();strokeTo(strokeRow,strokeColumn);return;}
        for(int i=int(t.notes.size())-1;i>=0;--i)if(noteRect(t.notes[size_t(i)]).contains(e.position)){
            rollCheckpoint();if(e.mods.isRightButtonDown()){t.notes.erase(t.notes.begin()+i);rerender(editor);return;}
            removeDrum=t.kind==2&&!e.mods.isShiftDown();activeNote=i;velocity.setValue(t.notes[size_t(i)].velocity*100,dontSendNotification);dragResize=t.kind==1&&e.x>noteRect(t.notes[size_t(i)]).getRight()-7;dragOffset=timeAt(e.x)-t.notes[size_t(i)].start;repaint(editBounds);return;
        }
        if(e.mods.isRightButtonDown())return;drawing=true;rollCheckpoint();auto step=scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm);auto start=std::floor(timeAt(e.x)/step)*step;int key=keyAt(e.y);t.notes.push_back({key,start,t.kind==2?.06:step,velocity.getValue()/100.});activeNote=int(t.notes.size())-1;dragResize=false;dragOffset=0;engine.preview(key,t.kind,t.wave);rerender(editor);
    }
    void mouseDrag(const MouseEvent& e)override{
        if(dial>=0&&editor>=0){changeDial(engine.session.tracks[size_t(editor)],rangeFor(dial).value(initialDial-e.getDistanceFromDragStartY()*(e.mods.isShiftDown()?.2:1.)/150));return;}if(panel&&editor>=0&&editBounds.contains(e.getMouseDownPosition())){panelClick(e.getPosition(),true);return;}if(e.getMouseDownY()<30){dragger.dragComponent(getTopLevelComponent(),e,nullptr);return;}
        if(!validRoll()||!gridRect().contains(e.getMouseDownPosition())||!editingAllowed())return;
        if(e.getDistanceFromDragStart()<3)return;
        removeDrum=false;
        if(drawing||erasing){
            double unit=scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm);int col=int(timeAt(e.x)/unit);
            if(rollRows()==8)strokeTo(keyAt(e.y),col);
            else if(activeNote>=0){
                auto& n=engine.session.tracks[size_t(editor)].notes.at(size_t(activeNote));n.key=keyAt(e.y);
                n.start=std::min(col,strokeColumn)*unit;n.length=(std::abs(col-strokeColumn)+1)*unit;repaint(editBounds);
            }
            return;
        }
        if(activeNote<0)return;auto& t=engine.session.tracks[size_t(editor)];if(activeNote>=int(t.notes.size()))return;
        auto& n=t.notes[size_t(activeNote)];auto step=e.mods.isAltDown()?.001:scratch::grid(gridBox.getSelectedId()-1,engine.session.bpm);if(dragResize)n.length=std::max(step,std::round((timeAt(e.x)-n.start)/step)*step);else{n.start=std::max(0.,std::round((timeAt(e.x)-dragOffset)/step)*step);n.key=keyAt(e.y);n.original=-1;}repaint(editBounds);
    }
    void mouseUp(const MouseEvent&)override{if(mouseNote>=0){engine.releaseKey(mouseNote);mouseNote=-1;repaint(editBounds);}if(dial>=0){dial=-1;if(editor>=0)rerender(editor);return;}if(validRoll()&&(activeNote>=0||erasing)&&editingAllowed()){
            auto& notes=engine.session.tracks[size_t(editor)].notes;
            if(removeDrum&&activeNote>=0&&activeNote<int(notes.size())){notes.erase(notes.begin()+activeNote);activeNote=-1;}
            drawing=erasing=removeDrum=false;rerender(editor);updateRoll();
        }
    }
};
class ScratchApp : public JUCEApplication {
    class Window:public DocumentWindow{
    public:Window():DocumentWindow("Scratch",rgb(0x231f20),DocumentWindow::allButtons){setUsingNativeTitleBar(false);setTitleBarHeight(0);setTitleBarButtonsRequired(0,false);setResizable(true,true);setResizeLimits(910,720,2400,1600);setContentOwned(new MainView(),true);centreWithSize(1028,780);setVisible(true);}
    void closeButtonPressed()override{JUCEApplication::getInstance()->systemRequestedQuit();}
    };
    std::unique_ptr<Window> window;
public:
    const String getApplicationName()override{return "Scratch";}
    const String getApplicationVersion()override{return "0.1.0";}
    bool moreThanOneInstanceAllowed()override{return true;}
    void initialise(const String& args)override{
        if(args.contains("--verify")){auto dir=File::getCurrentWorkingDirectory().getChildFile("verification");dir.createDirectory();auto view=std::make_unique<MainView>(true);bool ok=view->verify(dir);view.reset();if(ok){auto ui=std::make_unique<MainView>(true);ok=ui->clickChecks(dir);}setApplicationReturnValue(ok?0:1);quit();return;}
        window=std::make_unique<Window>();}
    void shutdown()override{window.reset();}
};
}
START_JUCE_APPLICATION(ScratchApp)
