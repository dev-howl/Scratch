#include "Core.h"
#include "Tuner.h"
#include <iostream>
#define CHECK(x) do { if(!(x)){std::cerr<<"Failed: " #x "\n";return 1;} } while(false)
int main(){
 using namespace scratch;
 Note n{60,.37,.25,.8};
 quantize(n,0,120);CHECK(n.start==.5);
 quantize(n,2,120);CHECK(n.start==.375);
 quantize(n,-1,120);CHECK(n.start==.37);
 auto gains=pan(0);CHECK(std::abs(gains.first*gains.first+gains.second*gains.second-1)<.00001);
 CHECK(sample({0,1},.5)==.5f);
 CHECK(sample({1},-1)==0);
 CHECK(resample({0,1,0,1},24000).size()==8);
 auto tone=render({n},false);CHECK(tone.size()>24000);
 CHECK(*std::max_element(tone.begin(),tone.end())>.05);
 auto hit=render({Note{0,0,.06,.8}},true);CHECK(hit.size()==26401||hit.size()==26400);
 CHECK(target(61.1,0,1)==62);
 CHECK(render({Note{60,-1,.25,.8}},false).empty());
 Tuner tuner(48000);tuner.set(0,0,85);for(int i=0;i<96000;++i)CHECK(std::isfinite(tuner.process(float(.4*std::sin(2*pi*445*i/48000)))));
 std::cout<<"Scratch core tests passed\n";
}
