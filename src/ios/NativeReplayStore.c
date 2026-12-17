#include "NativeReplayStore.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <zlib.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#define Digest CC_SHA256
#else
#include <openssl/sha.h>
#define Digest SHA256
#endif

// arm64 little endian, build and version bound. Digest covers the header and all slices.
typedef struct { char magic[8], battle[36]; uint32_t size[4]; } Header;
static const char magic[]="NR133341";
static size_t Length(const Header *h) {
    size_t n=sizeof *h+32;
    for (int i=0;i<4;i++) {
        if (!h->size[i] || h->size[i]>NRLimit-n) return 0;
        n+=h->size[i];
    }
    return n;
}

bool NRSave(const char *path,const char *battle,const NRParts *p,size_t *written) {
    if (!path || !battle || strlen(battle)!=36) return false;
    Header h;
    memcpy(h.magic,magic,8);
    memcpy(h.battle,battle,36);
    memcpy(h.size,p->size,sizeof h.size);
    size_t n=Length(&h);
    if (!n) return false;
    unsigned char *raw=malloc(n);
    if (!raw) return false;
    memcpy(raw,&h,sizeof h);
    size_t pos=sizeof h;
    for (int i=0;i<4;i++) {
        memcpy(raw+pos,p->data[i],p->size[i]);
        pos+=p->size[i];
    }
    Digest(raw,(uint32_t)pos,raw+pos);
    z_stream s={0};
    bool ok=false;
    if (deflateInit2(&s,1,Z_DEFLATED,31,8,Z_DEFAULT_STRATEGY)==Z_OK) {
        s.next_in=raw;
        s.avail_in=(unsigned)n;
        s.avail_out=(unsigned)deflateBound(&s,n);
        unsigned char *packed=malloc(s.avail_out);
        s.next_out=packed;
        char *tmp=malloc(strlen(path)+12);
        if (tmp && packed && deflate(&s,Z_FINISH)==Z_STREAM_END) {
            sprintf(tmp,"%s.tmp.XXXXXX",path);
            int fd=mkstemp(tmp);
            if (fd>=0) {
                bool full=write(fd,packed,s.total_out)==(ssize_t)s.total_out;
                ok=close(fd)==0 && full && rename(tmp,path)==0;
                if (!ok) unlink(tmp);
                else *written=s.total_out;
            }
        }
        free(tmp);
        free(packed);
        deflateEnd(&s);
    }
    free(raw);
    return ok;
}

void *NRLoad(const char *path,const char *battle,NRParts *p) {
    if (!path || !battle || strlen(battle)!=36) return NULL;
    FILE *f=fopen(path,"rb");
    if (!f) return NULL;
    unsigned char *raw=NULL, input[16384], digest[32];
    z_stream s={0};
    if (inflateInit2(&s,31)!=Z_OK) { fclose(f); return NULL; }
    Header h;
    s.next_out=(unsigned char *)&h;
    s.avail_out=sizeof h;
    size_t n=0;
    int rc=Z_OK;
    while (rc==Z_OK && s.total_in<=NRLimit+65536) {
        if (!s.avail_in) {
            s.next_in=input;
            s.avail_in=(unsigned)fread(input,1,sizeof input,f);
            if (!s.avail_in) break;
        }
        rc=inflate(&s,Z_NO_FLUSH);
        if (!s.avail_out && !raw) {
            if (memcmp(h.magic,magic,8) || memcmp(h.battle,battle,36) ||
                !(n=Length(&h)) || !(raw=malloc(n+1))) break;
            memcpy(raw,&h,sizeof h);
            s.next_out=raw+sizeof h;
            s.avail_out=(unsigned)(n+1-sizeof h);
        }
    }
    bool ok=raw && rc==Z_STREAM_END && s.total_out==n && !s.avail_in &&
        fgetc(f)==EOF && !ferror(f);
    inflateEnd(&s);
    fclose(f);
    if (ok) {
        Digest(raw,(uint32_t)n-32,digest);
        ok=!memcmp(digest,raw+n-32,32);
    }
    if (!ok) { free(raw); return NULL; }
    size_t pos=sizeof h;
    for (int i=0;i<4;i++) {
        p->data[i]=raw+pos;
        p->size[i]=h.size[i];
        pos+=h.size[i];
    }
    return raw;
}

int NRDelete(const char *path) { return unlink(path); }
