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
inline double oscillator(double phase,int wave) {
    phase-=std::floor(phase);
    switch(wave){case 1:return 2*phase-1;case 2:return phase<.5?1:-1;case 3:return 1-4*std::abs(phase-.5);default:return std::sin(2*pi*phase);}
}
inline float synth(int key,double age,double len,int wave=0) {
    if(age<0||age>=len+.12)return 0;
    auto f=440*std::pow(2.,(key-69)/12.);
    auto env=std::min(1.,age/.008)*std::min(1.,std::max(0.,(len+.12-age)/.12));
    return float(.28*env*(oscillator(age*f,wave)+.25*oscillator(age*f*2,wave)));
}
inline float drum(int key,double t) {
    if(t<0||t>=.55)return 0;
    auto i=uint32_t(t*rate)+uint32_t(key)*1234567U;
    i^=i<<13;i^=i>>17;i^=i<<5;
    auto noise=double(i)/2147483648.-1.;
    if(key==0)return float(.85*std::sin(2*pi*(45*t+2*(1-std::exp(-t*40))))*std::exp(-t*12));
    if(key==1)return float(.45*(noise+.3*std::sin(2*pi*175*t))*std::exp(-t*19));
    if(key==2)return float(.45*noise*std::exp(-t*21));
    if(key==3||key==4)return float(.36*noise*std::exp(-t*(key==3?50:9)));
    return float(.55*(.5*noise+std::sin(2*pi*(75+key*28)*t))*std::exp(-t*(12+key)));
}
inline std::vector<float> render(const std::vector<Note>& notes,bool drums,int wave=0) {
    double end=0;
    for(auto& n:notes) if(std::isfinite(n.start)&&std::isfinite(n.length)&&n.start>=0&&n.length>0)
        end=std::max(end,n.start+(drums?.55:n.length+.12));
    std::vector<float> out(size_t(std::min(double(maxFrames),std::ceil(end*rate))),0.f);
    for(auto& n:notes) {
        if(n.key<0||n.key>(drums?7:127)||!std::isfinite(n.start)||!std::isfinite(n.length)||!std::isfinite(n.velocity)||n.start<0||n.length<=0||n.start*rate>=out.size())continue;
        auto start=size_t(std::round(n.start*rate));
        auto stop=size_t(std::min(double(out.size()),std::ceil((n.start+(drums?.55:n.length+.12))*rate)));
        for(auto i=start;i<stop;++i) {
            double t=(i-start)/rate;
            out[i]+=float(std::clamp(n.velocity,0.,1.))*(drums?drum(n.key,t):synth(n.key,t,n.length,wave));
        }
    }
    for(auto& v:out)v=std::clamp(v,-1.f,1.f);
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
