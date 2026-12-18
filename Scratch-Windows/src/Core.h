#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>
#include <array>
#include <limits>
#include <utility>
namespace scratch {
constexpr double rate=48000, pi=3.14159265358979323846;
constexpr size_t maxFrames=48000*60*15;
struct Note { int key=60; double start=0, length=.25, velocity=.8, original=-1; };
inline double grid(int index,int bpm) {
    constexpr double factors[]={1,.5,.25,.125,2./3,1./3,1./6};
    return 60./std::clamp(bpm,40,240)*factors[std::clamp(index,0,6)];
}
inline void quantize(Note& n,int index,int bpm) {
    const auto source=n.original<0?n.start:n.original;
    n.start=index<0?source:std::max(0.,std::round(source/grid(index,bpm))*grid(index,bpm));
    n.original=n.start==source?-1:source;
}
inline std::pair<float,float> pan(float p) {
    auto a=(std::clamp(p,-1.f,1.f)+1)*pi/4;
    return {float(std::cos(a)),float(std::sin(a))};
}
inline float sample(const std::vector<float>& data,double pos) {
    if(!std::isfinite(pos)||pos<0||pos>=double(data.size())) return 0;
    auto i=size_t(pos); auto j=std::min(i+1,data.size()-1);
    return float(data[i]+(data[j]-data[i])*(pos-i));
}
inline std::vector<float> resample(const std::vector<float>& data,double from,double to=rate) {
    if(!std::isfinite(from)||!std::isfinite(to)||from<=0||to<=0||data.empty())return {};
    auto length=std::min(double(maxFrames),std::round(data.size()*to/from));
    std::vector<float> output(size_t(length),0.f);
    for(size_t i=0;i<output.size();++i) output[i]=sample(data,i*from/to);
    return output;
}
// ScratchCore SynthEngine, DrumEngine and Roll translated to C++.
// Both live voices and offline note editing run the same state machines.
struct Patch {
    int preset=0; bool mono=true; int waves[3]={1,2,0};
    // OSC1 octave, level; OSC2 octave, detune, level; mix; LFO; filter; filter and amp ADSR.
    std::array<double,23> v={0,1,0,8,.7,0,.07,.75,5.5,9,0,1800,.3,2.2,.5,.004,.35,.4,.25,.008,.2,.85,.22};
    double detune1=0;
    static Patch factory(int i){
        Patch p;p.preset=i;p.mono=i<2;
        if(i==1)p.v={-1,1,-2,0,.8,0,.03,.85,4,0,0,380,.35,2.6,.3,.001,.2,.12,.1,.002,.3,.85,.09};
        if(i==2){p.waves[1]=1;p.waves[2]=3;p.detune1=-9;
            p.v={0,1,0,11,.9,.02,0,.7,.22,3,.55,1300,.18,1.4,.6,1.1,1.6,.55,1.6,.9,1,.85,1.8};}
        if(i==3){p.waves[1]=1;p.v={0,1,0,0,0,0,0,.8,5,0,0,9000,.1,0,0,.005,.3,.5,.3,.005,.2,.9,.25};}
        return p;
    }
};
struct Kit {struct Drum {double tune=0,decay=1,level=.8;}; Drum voices[8];double volume=.8,swing=0;};
inline uint32_t shift(uint32_t& seed){seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;return seed;}
inline double white(uint32_t& seed){return int32_t(shift(seed))/2147483648.;}
struct Drums {
    struct HP {double px=0,py=0;
        double run(double x,double hz,double sr){py=std::exp(-2*pi*hz/sr)*(py+x-px);px=x;return py;}
    };
    struct Voice {int age=-1,choke=-1;uint32_t seed=1;double p=0,q=0,fs=1,ds=1,gain=1,ph[8]={},ic1=0,ic2=0;HP a,b,c;};
    Voice voices[8];Kit kit;double sr=rate;
    Drums(){for(unsigned i=0;i<8;i++)voices[i].seed=(0x9e3779b9u+i*0x85ebca6bu)|1u;}
    void fire(int i,double vel){
        if(i<0||i>7)return;
        auto& v=voices[i];auto seed=v.seed;v=Voice{};v.age=0;v.seed=seed;
        auto d=kit.voices[i];v.fs=std::pow(2.,d.tune/12);v.ds=d.decay;v.gain=(.35+.65*vel)*d.level;
        if(i==3)voices[4].choke=0;
    }
    double tick(int i){
        auto& v=voices[i];double t=v.age++/sr,fs=v.fs,ds=v.ds,x=0,len=1;
        switch(i){
        case 0:{
            double f=48*fs;v.p+=2*pi*(f+f*2.6*std::exp(-t/.032))/sr;
            x=std::tanh((std::sin(v.p)*std::exp(-t/(.26*ds))+white(v.seed)*std::exp(-t/.0015)*.35)*1.7)*.9;len=.26*ds*9;break;}
        case 1:{
            double bend=1+.25*std::exp(-t/.02);v.p+=2*pi*185*fs*bend/sr;v.q+=2*pi*330*fs*bend/sr;
            double tone=(std::sin(v.p)*.6+std::sin(v.q)*.4)*std::exp(-t/(.07*ds));
            x=std::tanh((tone*.55+v.a.run(white(v.seed),1800,sr)*std::exp(-t/(.13*ds))*.9)*1.4);len=.14*ds*9;break;}
        case 2:{
            double g=std::tan(pi*std::min(sr*.45,1100*std::sqrt(fs))/sr),a=1/(1+g*(g+.8)),b=g*a,c=g*b;
            double z=white(v.seed)-v.ic2,u=a*v.ic1+b*z,w=v.ic2+b*v.ic1+c*z;v.ic1=2*u-v.ic1;v.ic2=2*w-v.ic2;
            double burst=.0105,env=t<burst*3?std::exp(-std::fmod(t,burst)/.0028):.9*std::exp(-(t-burst*3)/(.11*ds));
            x=std::tanh(u*env*2.4);len=burst*3+.11*ds*9;break;}
        case 3:case 4:case 7:{
            constexpr double metal[]={205.3,304.4,369.6,522.7,540.,800.},wash[]={1.,1.4471,1.617,1.9265,2.5028,2.6637,3.7,4.3};
            double sq=0;for(int k=0;k<(i==7?8:6);k++){auto& p=v.ph[k];p+=(i==7?300*wash[k]:metal[k])*fs/sr;p-=std::floor(p);sq+=p<.5?1:-1;}
            if(i==7){
                double y=v.b.run(v.a.run(sq/8*.7+white(v.seed)*.6,4500,sr),3000,sr);
                x=y*std::min(1.,t/.003)*std::exp(-t/(.85*ds))*(1+.2*std::sin(2*pi*37*t))*.55;len=.85*ds*7;
            }else{
                double y=v.b.run(v.a.run(sq/6,7000,sr),7000,sr)+v.c.run(white(v.seed),6000,sr)*.25;
                double tau=(i==4?.26:.028)*ds,env=std::exp(-t/tau);
                if(v.choke>=0){env*=std::exp(-v.choke++/(.004*sr));if(v.choke>int(.03*sr))v.age=-1;}
                x=y*env*1.15;len=tau*9;
            }break;}
        default:{
            double f=(i==5?98:160)*fs;v.p+=2*pi*(f+f*.8*std::exp(-t/.045))/sr;
            double tau=(i==5?.34:.26)*ds,e=std::exp(-t/tau);
            x=std::tanh((std::sin(v.p)*e+.12*std::sin(2*v.p)*e+white(v.seed)*std::exp(-t/.002)*.2)*1.4)*.9;len=tau*9;break;}
        }
        if(t>len||!std::isfinite(x)){v.age=-1;return 0;}return x*v.gain;
    }
    float next(){double sum=0;for(int i=0;i<8;++i)if(voices[i].age>=0)sum+=tick(i);return float(std::tanh(sum*kit.volume*1.2));}
};
struct Synth {
    struct Env {int stage=0;double level=0;
        void tick(const double* c){
            if(stage==1){level+=c[0];if(level>=1){level=1;stage=2;}}
            else if(stage==2||stage==3){level+=(c[2]-level)*c[1];if(stage==2&&std::abs(level-c[2])<.0001){stage=3;level=c[2];}}
            else if(stage==4){level-=level*c[3];if(level<.0001){level=0;stage=0;}}
        }
    };
    struct Voice {int key=-1;unsigned order=0;bool gate=false;double vel=0,p=0,q=0,logF=0,target=0,drift=0,ic1=0,ic2=0,dt1=0,dt2=0,a=1,b=0,c=0;uint32_t seed=1;Env amp,flt;};
    std::array<Voice,8> voices{};std::array<int,128> held{};int count=0;
    Patch patch;double sr=rate,phase=0,lfo=0,volume=.8,coef[8]={};unsigned counter=0,block=0;uint32_t rng=0x12345678;
    static double blep(double t,double d){if(t<d){double x=t/d;return x+x-x*x-1;}if(t>1-d){double x=(t-1)/d;return x*x+x+x+1;}return 0;}
    static double osc(int wave,double t,double d){
        if(wave==1)return 2*t-1-blep(t,d);
        if(wave==2)return (t<.5?1:-1)+blep(t,d)-blep(t<.5?t+.5:t-.5,d);
        if(wave==3)return 4*std::abs(t-.5)-1;
        return std::sin(2*pi*t);
    }
    void prepare(Voice& v){
        auto& p=patch.v;double mod=lfo*p[9]+v.drift;
        v.dt1=std::min(sr*.45,std::pow(2.,v.logF+(p[0]*1200+patch.detune1+mod)/1200))/sr;
        v.dt2=std::min(sr*.45,std::pow(2.,v.logF+(p[2]*1200+p[3]+mod)/1200))/sr;
        double cutoff=std::clamp(p[11]*std::pow(2.,p[13]*v.flt.level+lfo*p[10]+p[14]*(v.logF-std::log2(261.6256))),20.,sr*.45);
        double g=std::tan(pi*cutoff/sr),k=2-1.96*p[12];v.a=1/(1+g*(g+k));v.b=g*v.a;v.c=g*v.b;
    }
    static double pitch(int n){return std::log2(440*std::pow(2.,(n-69)/12.));}
    void forget(int n){count=int(std::remove(held.begin(),held.begin()+count,n)-held.begin());}
    void on(int n,double vel){
        if(n<0||n>127)return;
        Voice* chosen=&voices[0];
        if(patch.mono){forget(n);held[count++]=n;}
        else{
            auto it=std::find_if(voices.begin(),voices.end(),[n](auto& v){return v.gate&&v.key==n;});
            if(it==voices.end())it=std::find_if(voices.begin(),voices.end(),[](auto& v){return v.key<0;});
            if(it==voices.end())it=std::min_element(voices.begin(),voices.end(),[](auto& a,auto& b){return a.order<b.order;});
            chosen=&*it;
        }
        auto& v=*chosen;bool fresh=v.key<0,legato=patch.mono&&v.gate;
        v.key=n;v.gate=true;v.vel=vel;v.order=++counter;v.target=pitch(n);
        if(fresh||patch.v[6]<.002||!patch.mono)v.logF=v.target;
        if(!legato){
            v.amp.stage=v.flt.stage=1;
            if(fresh){v.amp.level=v.flt.level=v.ic1=v.ic2=0;v.p=shift(rng)/4294967296.;v.q=shift(rng)/4294967296.;}
            v.drift=(shift(rng)/4294967296.-.5)*6;v.seed=(counter*2654435761u)|1u;
        }
        prepare(v);
    }
    void off(int n){
        forget(n);
        if(patch.mono&&count){auto& v=voices[0];v.key=held[count-1];v.target=pitch(v.key);if(patch.v[6]<.002)v.logF=v.target;return;}
        for(auto& v:voices)if(v.key==n&&v.gate){v.gate=false;v.amp.stage=v.flt.stage=4;}
    }
    float next(){
        auto& p=patch.v;
        if((block++%32)==0){
            for(int j=0;j<8;j+=4){
                coef[j]=1/(std::max(.001,p[15+j])*sr);coef[j+1]=1-std::exp(-4.6/(std::max(.001,p[16+j])*sr));
                coef[j+2]=p[j+17];coef[j+3]=1-std::exp(-4.6/(std::max(.001,p[18+j])*sr));
            }
            phase+=p[8]*32/sr;phase-=std::floor(phase);lfo=osc(patch.waves[2],phase,0);
            double glide=p[6]<.002?1:1-std::exp(-32/(sr*p[6]/3));
            for(auto& v:voices)if(v.key>=0){v.logF+=(v.target-v.logF)*glide;prepare(v);}
        }
        float out=0;
        for(auto& v:voices)if(v.key>=0){
            v.amp.tick(coef+4);v.flt.tick(coef);
            double z=(osc(patch.waves[0],v.p,v.dt1)*p[1]+osc(patch.waves[1],v.q,v.dt2)*p[4]+white(v.seed)*p[5])*.5-v.ic2;
            double u=v.a*v.ic1+v.b*z,w=v.ic2+v.b*v.ic1+v.c*z;
            v.ic1=2*u-v.ic1;v.ic2=2*w-v.ic2;
            out+=float(w*v.amp.level*(.25+.75*v.vel));v.p+=v.dt1;v.p-=std::floor(v.p);v.q+=v.dt2;v.q-=std::floor(v.q);
            if(!v.amp.stage&&block%32==0)v.key=-1;
        }
        volume+=(p[7]*.6-volume)*.002;return float(std::tanh(double(out)*volume*1.6));
    }
};
inline std::vector<float> render(const std::vector<Note>& notes,bool drums,const Patch& patch={},const Kit& kit={}){
    struct Event{size_t frame;int key;double vel;};
    std::vector<Event> events;double end=0;
    for(auto& n:notes){
        if(n.key<0||n.key>(drums?7:127)||!std::isfinite(n.start)||!std::isfinite(n.length)||!std::isfinite(n.velocity)||n.start<0||n.length<=0||n.start*rate>=maxFrames)continue;
        double tail[]={2.34,1.26,1.022,.252,2.34,3.06,2.34,5.95};
        end=std::max(end,n.start+(drums?tail[n.key]*kit.voices[n.key].decay:n.length+patch.v[22]*2.1));
        events.push_back({size_t(std::round(n.start*rate)),n.key,std::clamp(n.velocity,0.,1.)});
        if(!drums)events.push_back({size_t(std::min(double(maxFrames),std::round((n.start+n.length)*rate))),n.key,0});
    }
    std::stable_sort(events.begin(),events.end(),[](auto& a,auto& b){return a.frame==b.frame?a.vel<b.vel:a.frame<b.frame;});
    std::vector<float> out(size_t(std::min(double(maxFrames),std::ceil(end*rate))),0.f);
    Synth synth;synth.patch=patch;Drums kitEngine;kitEngine.kit=kit;size_t j=0;
    for(size_t i=0;i<out.size();++i){
        while(j<events.size()&&events[j].frame==i){auto e=events[j++];if(drums)kitEngine.fire(e.key,e.vel);else if(e.vel>0)synth.on(e.key,e.vel);else synth.off(e.key);}
        out[i]=drums?kitEngine.next():synth.next();
    }
    return out;
}
inline int target(double midi,int root,int scale) {
    constexpr unsigned masks[]={4095,2741,1453,2477,661,1193};
    auto mask=masks[std::clamp(scale,0,5)]; int best=int(std::round(midi)); double d=100;
    for(int k=best-6;k<=int(std::round(midi))+6;++k)
        if((mask&(1u<<((k-root)%12+12)%12))&&std::abs(k-midi)<d){best=k;d=std::abs(k-midi);}
    return best;
}
}
