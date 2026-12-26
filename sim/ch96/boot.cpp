// End-to-end boot using original test instructions and the WIDE HPS file protocol.
#include "Vboot.h"
#include <cstdint>
#include <cstdio>
#include <stdexcept>
#include <vector>

static constexpr unsigned RAM = 0x10000000, ROM = 0x18000000;
static std::vector<uint64_t> mem((129u << 20) / 8);
static Vboot b;
static unsigned cycle, pending, ptr, delay, rom_writes;

static void check(bool ok, const char* message) {
    if (!ok) {
        std::fprintf(stderr,"cycle %u, DDR %08x, running %d, overlay %d\n",
                     cycle,b.addr << 3,b.running,b.overlay);
        throw std::runtime_error(message);
    }
}

static uint32_t read32(unsigned phys) {
    return mem.at((phys - RAM) >> 3) >> ((phys & 4) * 8);
}

static void step(unsigned n = 1) {
    while (n--) {
        b.clk=0;
        b.busy=(++cycle % 23) < 6;
        b.ready=pending && !delay && cycle%3;
        if (b.ready) {
            b.dout=mem.at(ptr++);
            --pending;
        }
        if (delay) --delay;
        b.eval();
        if (!b.busy && (b.rd || b.wr)) {
            unsigned phys = b.addr << 3;
            check(!pending && !b.ready && !(b.rd && b.wr), "overlap");
            check(phys>=RAM && phys<ROM+0x100000, "DDR escaped reservation");
            if (b.rd) {
                check(b.count==2 && !(phys&15), "line alignment");
                pending=2; ptr=(phys-RAM)>>3; delay=4;
            } else {
                if (phys>=ROM) {
                    check(!b.running, "ROM protection");
                    ++rom_writes;
                }
                check(b.count==1, "write length");
                auto &word=mem.at((phys-RAM)>>3);
                for (int i=0;i<8;i++) if (b.be & (1<<i)) {
                    const uint64_t mask=uint64_t(255)<<(8*i);
                    word=(word & ~mask) | (b.din & mask);
                }
            }
        }
        b.clk=1;
        b.eval();
        check(!b.running || !b.fault,"68040 exception or halt");
    }
}

static void send(unsigned word) {
    b.word=word; b.strobe=1; step(); b.strobe=0; step(4);
    for (int i=0;b.waiting && i<100;i++) step();
    check(!b.waiting,"HPS wait timeout");
}

static void end_command() { b.fp=0; b.uio=0; step(5); }

static void status(unsigned flags) {
    b.uio=1; send(0x1e); send(flags);
    for (int i=1;i<8;i++) send(0);
    end_command();
}

static void transfer(const std::vector<uint16_t> &rom) {
    b.fp=1; send(0x55); send(0); end_command();
    b.fp=1; send(0x53); send(0xff); end_command();
    b.fp=1; send(0x54);
    for (auto v:rom) send(uint16_t(v<<8 | v>>8));
    end_command();
    b.fp=1; send(0x53); send(0); end_command();
}

static void frame(unsigned width,unsigned height) {
    unsigned lines=0,pixels=0,frames=0;
    for (int i=0;i<6000000;i++) {
        bool vs=b.vs;
        step();
        if (!vs && b.vs) {
            if (frames && lines==height) {
                std::printf("PASS %ux%u active raster\n",width,height);
                return;
            }
            ++frames; lines=0; pixels=0;
        }
        if (frames && b.pixel) {
            if (b.de) ++pixels;
            else if (pixels) {
                check(pixels==width,"active width");
                ++lines; pixels=0;
            }
        }
    }
    check(false,"no complete frame");
}

int main() {
    std::setbuf(stdout,nullptr);
    b.reset=1; step(20); b.reset=0; step(20);
    status(0);
    // Report slot 2 empty so that PRAM starts on defaults.
    b.uio=1; send(0x1d); for(int i=0;i<4;i++) send(0); end_command();
    b.uio=1; send(0x1c); send(4); end_command();
    transfer({0x1234,0xabcd});
    check(!b.loaded && !b.running,"short ROM started the machine");

    // Reset SSP, reset PC, then MOVE.L #immediate,(abs).L and read back
    // through D0. Copy the results to low memory for independent inspection.
    std::vector<uint16_t> image{0x0001,0x0000,0x4000,0x0008};
    auto emit32=[&](uint32_t v){image.push_back(v>>16); image.push_back(v);};
    auto store=[&](uint32_t a,uint32_t v){
        image.push_back(0x23fc); emit32(v); emit32(a);
    };
    auto copy=[&](uint32_t a,uint32_t dest){
        image.push_back(0x2039); emit32(a); image.push_back(0x23c0); emit32(dest);
    };
    const unsigned probes[] = {0x001002,0x01fffffc,0x03fffffc,0x07fffffc,
                               0x08000000,0xf9000100,0x40000000};
    for(unsigned i=0;i<7;i++) {
        store(probes[i],0x2468ace0+i);
        copy(probes[i],0x2000+4*i);
    }
    store(0x2020,0xc0decafe);
    image.push_back(0x60fe); // BRA.S *
    image.resize(524288,0x4e71);
    rom_writes=0; transfer(image);
    check(b.loaded && b.running && rom_writes==524288,"1 MiB ROM load");
    for(unsigned i=0;i<image.size();i+=2)
        check(read32(ROM+2*i)==((unsigned(image[i])<<16)|image[i+1]),"ROM data");
    std::puts("PASS WIDE HPS upload and short image rejection");

    for(unsigned cfg=0;cfg<3;cfg++) {
        if (cfg) {
            unsigned flags=(cfg<<3)|(cfg==2 ? 32:0);
            status(flags);
            check(b.cfg==cfg-1,"RAM changed before reset");
            status(flags|1);
            check(!b.running && b.overlay && b.cfg==cfg,"reset sampling");
            for (unsigned a=0x2000;a<=0x2020;a+=8) mem[a>>3]=0;
            status(flags);
        }
        for (int i=0;i<50000 && read32(RAM+0x2020)!=0xc0decafe;i++) step();
        check(!b.overlay && read32(RAM+0x2020)==0xc0decafe,"program failed to finish");
        for (unsigned i=0;i<7;i++) {
            unsigned expected=i==6 ? 0x10000 : (i<=4 && i>cfg+1) ? 0 : 0x2468ace0+i;
            auto got=read32(RAM+0x2000+i*4);
            if(got!=expected) std::fprintf(stderr,"probe %08x got %08x expected %08x\n",
                                            probes[i],got,expected);
            check(got==expected,"incorrect CPU readback");
        }
        std::printf("PASS 68040 boot, %u MiB decode, unaligned RAM, VRAM and ROM\n",32<<cfg);
        if (!cfg) {
            frame(640,480);
            check(!b.counter,"unexpected clock change at startup");
        }
        if (cfg==2) {
            frame(512,384);
            check(b.counter==0x21716,"wrong divider for 512 mode");
        }
    }
}
