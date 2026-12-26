// Adapted from the Chameleon96 Mac IIci scaler test. Model the three video
// slots, checking actual pixel data as well as output sync and DDR bounds.
#include "Vascal.h"
#include <algorithm>
#include <array>
#include <deque>
#include <iostream>
#include <stdexcept>
#include <vector>
using namespace std;

static constexpr unsigned base=0x1e800000, slotSize=0x200000, burst=256;

struct Bench {
    Vascal s;
    uint64_t video=0, hdmi=0, ram=0;
    unsigned edges=0, pixels=0, lines=0, frames=0, period=39722;
    unsigned cycles=0, writes=0, reads=0, peak=0, beat=0, matches=0;
    bool lastV=false,lastH=false;
    using Word = array<uint32_t,4>;
    vector<Word> mem = vector<Word>(slotSize*3/16);
    deque<Word> pending;

    Bench() {
        s.o_ce=0; s.run=s.iauto=1;
        s.mode=8; s.format=1;
        s.htotal=2200; s.hsstart=2008; s.hsend=2052; s.hdisp=1920; s.hmax=1919;
        s.vtotal=1125; s.vsstart=1084; s.vsend=1089; s.vdisp=1080; s.vmax=1079;
        s.reset_na=0;
        for(int i=0;i<32;++i) step();
        s.reset_na=1;
        for(int i=0;i<32;++i) step();
        s.o_ce=1;
    }

    void monitor() {
        if(!lastV && s.o_vs) {
            if(frames && (lines!=1125 || edges!=2200*1125 || pixels!=1920*1080))
                throw runtime_error("output timing");
            frames++;
            pixels=lines=edges=0;
        }
        if(!lastH && s.o_hs) ++lines;
        pixels+=s.o_de;
        if(s.o_de && s.o_r==s.i_r && s.o_g==s.i_g && s.o_b==s.i_b) ++matches;
        lastV=s.o_vs; lastH=s.o_hs;
        ++edges;
        if(edges>2200*1126) throw runtime_error("missing output sync");
    }

    void bridge() {
        s.avl_waitrequest=(++cycles%37)==0;
        s.avl_readdatavalid=!pending.empty();
        if(!pending.empty()) {
            for(int i=0;i<4;i++) s.avl_readdata[i]=pending.front()[i];
            pending.pop_front();
        }
        if(s.avl_waitrequest || !(s.avl_read || s.avl_write)) return;
        if(s.avl_burstcount!=16 || s.avl_read==s.avl_write)
            throw runtime_error("invalid Avalon burst");
        uint64_t a=uint64_t(s.avl_address)*16;
        if(a<base || a+burst>base+3*slotSize || (a-base)%slotSize+burst>slotSize)
            throw runtime_error("outside scaler slots");
        unsigned pos=(a-base)/16;
        if(s.avl_write) {
            peak=max(peak,unsigned((a-base)%slotSize)+burst);
            for (int i=0;i<4;i++) mem.at(pos+beat)[i]=s.avl_writedata[i];
            beat=(beat+1)%16;
            ++writes;
        } else {
            for (int i=0;i<16;i++) pending.push_back(mem.at(pos+i));
            ++reads;
        }
    }

    bool step() {
        uint64_t now=min({video,hdmi,ram});
        bool inputEdge=video==now, outputEdge=hdmi==now, busEdge=ram==now;
        if(busEdge) { bridge(); ram+=10000; }
        if(inputEdge) video+=period;
        if(outputEdge) hdmi+=13468;
        s.i_clk=inputEdge; s.o_clk=outputEdge; s.avl_clk=busEdge;
        s.eval();
        if(outputEdge && s.o_ce) monitor();
        s.i_clk=s.o_clk=s.avl_clk=0;
        s.eval();
        return inputEdge;
    }

    void check(bool small) {
        period=small?63841:39722;
        int height=small?384:480, width=small?512:640;
        int vstart=height+(small?1:10);
        s.i_ce=1;
        s.i_r=small?0x29:0x95; s.i_g=0x42; s.i_b=0xe3;
        peak=writes=reads=matches=0;
        for(int n=0;n<6;n++) {
            for(int y=0;y<(small?407:525);++y) {
                for(int x=0;x<(small?640:800);++x) {
                    s.i_de=x<width && y<height;
                    s.i_hs=x>=width+16 && x<width+16+(small?48:96);
                    s.i_vs=y>=vstart && y<vstart+(small?3:2);
                    while(!step()) {}
                }
            }
        }
        cout<<"source "<<s.i_hdmax+1<<"x"<<s.i_vdmax+1
            <<", writes "<<writes<<", reads "<<reads<<", peak "<<peak
            <<", matching pixels "<<matches<<endl;
        if(s.i_hdmax!=width-1 || s.i_vdmax!=height-1 || !reads ||
           peak<unsigned(width*height*3) || matches<1000000)
            throw runtime_error("scaler input geometry or pixels");
    }
};

int main() {
    Bench b;
    while(b.frames<2) b.step();
    cout<<"PASS 1920x1080 timing before first video input"<<endl;
    b.check(false);
    b.check(true);
    b.s.final();
    cout<<"PASS scaled Quadra RGB and sync, all accesses inside the three video slots"<<endl;
}
