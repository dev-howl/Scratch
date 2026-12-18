#pragma once
#include "Core.h"
#include <optional>
namespace scratch {
// Port of ScratchCore/LiveTuner.swift: rolling autocorrelation and cycle-aligned delay crossfades.
class Tuner {
    double rate_,slew,fadeStep;int stride,hop,window,maxLag;
    std::array<float,32768> history{};
    std::array<double,512> down{},energy{};
    std::array<double,128> correlation{};
    std::array<int,128> targets{};
    uint64_t cursor=0,index=0;int countdown=0,missed=0;
    double sum=0,delay=0,jump=0,fade=0,period=0,delta=0,goal=0,strength=0;
    std::optional<double> lastTarget;
    void analyse(float sample){
        sum+=sample;if(cursor%stride)return;double x=sum/stride;sum=0;auto i=int64_t(index),old=i-window;
        auto y=old>=0?down[size_t(old)&511]:0.;down[size_t(i)&511]=x;
        energy[size_t(i)&511]=(i==0?0:energy[size_t(i-1)&511])+x*x-y*y;
        for(int lag=5;lag<=std::min<int64_t>(i,maxLag);++lag)correlation[size_t(lag)]+=x*down[size_t(i-lag)&511]-(old>=lag?y*down[size_t(old-lag)&511]:0.);
        ++index;
    }
    std::optional<double> detect(){
        if(index<uint64_t(window+maxLag)||maxLag<=6)return {};
        auto i=index-1;double a=energy[i&511];if(a<=window*.000001)return {};
        double left=0,mid=0;
        for(int lag=5;lag<=maxLag;++lag){auto denominator=a+energy[(i-lag)&511];double right=denominator>0?2*correlation[size_t(lag)]/denominator:0.;
            if(lag>6&&mid>.78&&mid>right&&mid>=left){double offset=.5*(left-right)/(left-2*mid+right);return (lag-1+offset)*stride;}
            left=mid;mid=right;
        }return {};
    }
    void update(){
        auto p=detect();if(!p){if(++missed>=2)goal=0;if(missed>=4){lastTarget.reset();period=0;}return;}
        if(period>0&&std::abs(*p-period)>period*.18&&missed==0){missed=1;return;}
        missed=0;period=*p;double midi=69+12*std::log2(rate_/(440*period));int lo=std::clamp(int(std::floor(midi)),0,126);
        double a=targets[size_t(lo)],b=targets[size_t(lo+1)],t=std::abs(midi-a)<std::abs(midi-b)?a:b;
        if(lastTarget&&(*lastTarget==a||*lastTarget==b)&&std::abs(midi-*lastTarget)<std::abs(midi-t)+.2)t=*lastTarget;
        lastTarget=t;goal=1-std::pow(2.,(t-midi)*strength/12);
    }
    float read(double d)const{auto n=uint64_t(d),j=cursor-1-n;auto a=history[j&32767];return a+float(d-n)*(history[(j-1)&32767]-a);}
public:
    explicit Tuner(double sr):rate_(sr),slew(1-std::exp(-1/(sr*.008))),fadeStep(1/(sr*.004)),stride(std::max(1,int(std::round(sr/6000)))),hop(std::max(1,int(sr*.005))),window(std::min(256,int(sr/stride*.018))),maxLag(std::min(127,int(sr/stride/68))){}
    void set(int root,int scale,double sensitivity){strength=std::clamp(sensitivity/100.,0.,1.);for(int i=0;i<128;++i)targets[size_t(i)]=target(i,root,scale);}
    float process(float dry){
        if(strength<=0)return dry;
        history[cursor&32767]=dry;++cursor;analyse(dry);if(countdown==0){update();countdown=hop;}--countdown;
        delta+=(goal-delta)*slew;
        if(jump==0&&period>0&&missed==0){double margin=std::min(period*.35,std::abs(delta)*rate_*.005);if(delta<0&&delay<=margin)jump=period;else if(delta>0&&delay>=period+margin)jump=-period;}
        delay=std::clamp(delay+delta,std::max(0.,-jump),32765.);
        auto first=read(delay);if(jump==0)return first;
        fade=std::min(1.,fade+fadeStep);float w=float(fade*fade*(3-2*fade));float wet=first+w*(read(delay+jump)-first);
        if(fade>=1){delay+=jump;jump=fade=0;}return wet;
    }
};
}
