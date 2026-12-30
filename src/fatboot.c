// Real-mode FAT reader for the BIOS boot disk or a USB volume mapped as a disk.
#include <stdint.h>
#include "blcfg.h"
#include "efs_boot.h"
#include "desktop_preferences.h"
extern uint32_t videoMode;

extern void sectors(uint32_t lba, unsigned count);
extern void copy_high(uint32_t destination, unsigned bytes);
extern void print(const char *message);
#define BUF ((uint8_t *)0x1000)
#define CONFIG ((char *)0x3000)

static uint32_t efsStart, efsBlocks;
static uint32_t fat, root, rootSize, data, clusterCount, spc, rootCluster;
static unsigned wide;
typedef struct { uint32_t cluster, size, dir; } File;

static uint32_t word(const uint8_t *b) { return b[0] | b[1]<<8; }
static uint32_t dword(const uint8_t *b) { return word(b) | word(b+2)<<16; }

static int mountVolume(uint32_t base, uint32_t length) {
    spc = BUF[13];
    uint32_t total = word(BUF+19);
    if (!total) total = dword(BUF+32);
    uint32_t reserved = word(BUF+14), copies = BUF[16];
    uint32_t fatSize = word(BUF+22);
    wide = !fatSize;
    if (wide) fatSize = dword(BUF+36);
    if (word(BUF+11)!=512 || !spc || spc>128 || (spc & (spc-1)) ||
        !reserved || !copies || copies>2 || !fatSize || total>length ||
        reserved>=total || fatSize>(total-reserved)/copies) return 0;
    fat = base+reserved;
    root = fat+copies*fatSize;
    rootSize = (word(BUF+17)+15)/16;
    if (rootSize>=base+total-root) return 0;
    data = root+rootSize;
    clusterCount = (base+total-data)/spc;
    rootCluster = wide ? dword(BUF+44) : 0;
    return clusterCount>=4085 && (clusterCount>=65525)==wide &&
           (clusterCount+1)/(wide ? 128 : 256)<fatSize &&
           (wide ? rootCluster>=2 : rootSize!=0);
}

static void printHex(uint32_t value) {
    char text[9];
    text[8] = 0;
    for (int i=7; i>=0; --i, value>>=4)
        text[i] = "0123456789ABCDEF"[value & 15];
    print(text);
}

static int mountError(const char *reason, uint32_t lba) {
    print("\r\nEFI64-DOS: ");
    print(reason);
    print(" LBA=");
    printHex(lba);
    print(" data=");
    printHex(dword(BUF));
    print(" BPS=");
    printHex(word(BUF+11));
    print("\r\n");
    return 0;
}

static int bootTag(const char *tag) {
    for (unsigned i=0; i<8; ++i)
        if (BUF[432+i] != tag[i]) return 0;
    return 1;
}

static int mount(uint32_t stageLba) {
    // Both copies of stage two follow a boot sector. For the backup
    // copy this is the volume itself, even if a boot manager owns LBA 0.
    uint32_t base = stageLba - 1;
    uint32_t length = UINT32_MAX - base;
    sectors(base, 1);
    if (word(BUF+510) != 0xaa55)
        return mountError("Missing boot signature", base);

    // The MBR names the EFS partition. Optical and partition-relative
    // views carry an equivalent relative locator in the FAT boot record.
    if (bootTag("EFI64VB1") && dword(BUF+446)==EFS_MAGIC) {
        efsStart = base + dword(BUF+450);
        efsBlocks = dword(BUF+454);
        if (efsStart < base) return 0;
    } else {
        for (unsigned i=446; i<510; i+=16) {
            if (BUF[i+4]!=0xea || (dword(BUF+i+12)&7)) continue;
            efsStart=dword(BUF+i+8);
            efsBlocks=dword(BUF+i+12)>>3;
            break;
        }
    }
    if (!efsStart || !efsBlocks || efsBlocks>(UINT32_MAX-efsStart)/8)
        return mountError("Missing EFS partition",base);

    // A partition-relative BIOS view also has a FAT BPB at LBA 0.
    // Check the BPB as well as our tag in case firmware replaced the tag.
    if (base || !bootTag("EFI64BL1")) {
        if (mountVolume(base, length)) return 1;
        if (base || bootTag("EFI64VB1"))
            return mountError("Invalid FAT volume", base);
    }

    // Prefer the active partition. Some USB firmware clears its flag,
    // so also accept the EFI system partition on our own menu disk.
    const uint8_t *part = BUF+446;
    unsigned i = 0;
    while (i < 4 && part[16*i] != 0x80) ++i;
    if (i == 4) {
        if (!bootTag("EFI64BL1") || part[4] != 0xef)
            return mountError("No active MBR entry", 0);
        i = 0;
    }
    part += 16*i;
    base = dword(part+8);
    length = dword(part+12);
    if (!base || !length || length > UINT32_MAX-base)
        return mountError("Invalid partition bounds", 0);
    sectors(base, 1);
    if (word(BUF+510) != 0xaa55 || !mountVolume(base, length))
        return mountError("Invalid partition BPB", base);
    return 1;
}

static int valid(uint32_t c) { return c>=2 && c-2<clusterCount; }
static uint32_t first(uint32_t c) { return data+(c-2)*spc; }
static uint32_t next(uint32_t c) {
    unsigned per = wide ? 128 : 256;
    sectors(fat+c/per,1);
    unsigned offset = (c%per)*(wide ? 4 : 2);
    return wide ? dword(BUF+offset)&0xfffffff : word(BUF+offset);
}

static unsigned upper(unsigned c) { return c>='a' && c<='z' ? c-32 : c; }

static int shortMatch(const uint8_t *e, const char *name, unsigned n) {
    unsigned pos=0;
    for (unsigned i=0; i<11; i++) {
        if (e[i]==' ') continue;
        if (i==8 && (pos>=n || name[pos++]!='.')) return 0;
        if (pos>=n || upper(name[pos++])!=upper(e[i])) return 0;
    }
    return pos==n;
}

// Check VFAT fragments in reverse order without allocating a name buffer.
// Preserve the sequence across directory sector and cluster boundaries.
static int find(uint32_t dir, const char *name, unsigned n, File *out) {
    static const uint8_t offsets[]={1,3,5,7,9,14,16,18,20,22,24,28,30};
    int expected=-1;
    unsigned checksum=0;
    for (unsigned steps=0; steps<clusterCount && steps<65536; steps++) {
        if (dir && !valid(dir)) return -1;
        uint32_t start=dir ? first(dir) : root;
        for (unsigned s=0; s<(dir ? spc : rootSize); s++) {
            sectors(start+s,1);
            for (const uint8_t *e=BUF; e<BUF+512; e+=32) {
                if (!*e) return 0;
                if (*e!=0xe5 && e[11]==15) {
                    unsigned seq=*e&63;
                    if (*e&64) {
                        expected=(n+12)/13;
                        checksum=e[13];
                    }
                    if (!seq || seq!=(unsigned)expected || e[13]!=checksum) {
                        expected=-1;
                        continue;
                    }
                    --expected;
                    for (unsigned k=0; k<13; k++) {
                        unsigned j=(seq-1)*13+k;
                        unsigned c=word(e+offsets[k]);
                        if (j<n ? upper(c)!=upper(name[j]) : j==n && c!=0) expected=-1;
                    }
                    continue;
                }
                uint8_t sum=0;
                if (expected==0)
                    for (unsigned k=0; k<11; k++) sum=((sum>>1)|(sum<<7))+e[k];
                int match=expected==0 && sum==checksum;
                expected=-1;
                if (*e==0xe5 || (e[11]&8)) continue;
                if (!match && !shortMatch(e,name,n)) continue;
                out->cluster=word(e+26) | (wide ? word(e+20)<<16 : 0);
                out->size=dword(e+28);
                out->dir=e[11]&16;
                return 1;
            }
        }
        if (!dir) return 0;
        dir=next(dir);
        if (dir>=(wide ? 0xffffff8 : 0xfff8)) return 0;
        if (!dir) return -1;
    }
    return -1;
}

static int loadConfig(File *f) {
    uint32_t c=f->cluster, pos=0;
    if (f->dir || !f->size || f->size>CONFIG_LIMIT) return 0;
    while (pos<f->size) {
        if (!valid(c)) return 0;
        for (unsigned s=0; s<spc && pos<f->size; ++s) {
            sectors(first(c)+s,1);
            for (unsigned i=0; i<512 && pos<f->size; ++i) CONFIG[pos++]=BUF[i];
        }
        if (pos<f->size) c=next(c);
    }
    return 1;
}

static int readEfs(void *ctx, uint32_t block) {
    (void)ctx;
    if (block>=efsBlocks) return 0;
    sectors(efsStart+block*8,8);
    return 1;
}

static int emitKernel(void *ctx, uint32_t pos, uint32_t bytes, uint32_t size) {
    (void)ctx;
    (void)size;
    copy_high(0x101000+pos,bytes);
    return 1;
}

extern unsigned biosKey(void);
extern void biosClear(void);
static void menuClear(void) { biosClear(); }
static void menuPrint(const char *s) { print(s); }
static int menuKey(void) {
    unsigned key = biosKey();
    if ((key >> 8) == 0x48) return MENU_UP;
    if ((key >> 8) == 0x50) return MENU_DOWN;
    return key & 255;
}

unsigned load_kernel(BootCommands *startup, uint32_t stageLba) {
    static BootMenu menu;
    const char *path=DEFAULT_KERNEL;
    File f;
    if (!mount(stageLba)) return 0;
    int found=find(rootCluster,"blcfg.plist",11,&f);
    if (found) {
        if (found<0 || !loadConfig(&f)) goto invalid;
        CONFIG[f.size]=0;
        if (!parseConfig(CONFIG,f.size,&menu)) goto invalid;
        path=selectKernel(&menu,startup);
        const char *cmd=startup->line[0];
        if (startup->count==2 && consume(&cmd,"chain-grub") && !*cmd) {
            extern void biosGrub(void);
            if (stageLba<=1 || stageLba>UINT32_MAX-47) goto invalid;
            sectors(stageLba+47,1);
            if (word(BUF+510)!=0xaa55) goto invalid;
            biosGrub();
        }
    }
    print("Loading ");
    print(path);
    print("\r\n");
    EfsBoot reader;
    reader.buf=BUF;
    reader.blocks=efsBlocks;
    reader.context=0;
    reader.read=readEfs;
    reader.emit=emitKernel;
    unsigned size=bootEfsKernel(&reader,path,KERNEL_LIMIT);
    if (size) {
        startup->volumeId=reader.volume_id;
        unsigned len=bootEfsConfig(&reader,PREF_PATH,PREF_LIMIT);
        uint32_t mode=prefResolution((const char *)reader.buf,len);
        if (mode) videoMode=mode;
        // Keep the complete El Torito FAT + EFS view while INT 13h works.
        // The top 32 MiB of the E820-checked range is excluded from the heap.
        if (dword((const uint8_t *)0x7c00+436)==0x31444334) {
            unsigned n=efsStart+efsBlocks*8;
            if (!n || n>65536) return 0;
            startup->mediaLow=0x0c000000;
            for (unsigned i=0;i<n;) {
                unsigned count=n-i>16 ? 16 : n-i;
                sectors(i,count);
                copy_high(startup->mediaLow+512*i,512*count);
                i+=count;
            }
            startup->mediaSectors=n;
        }
        return size;
    }
    print("Cannot load kernel");
    return 0;
invalid:
    print("Invalid /blcfg.plist");
    return 0;
}
