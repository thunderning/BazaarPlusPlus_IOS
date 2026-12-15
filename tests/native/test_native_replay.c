#include "../../src/ios/NativeReplayStore.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <zlib.h>

int main(void) {
    const char *a="11111111-1111-1111-1111-111111111111";
    const char *b="22222222-2222-2222-2222-222222222222";
    char dir[]="/tmp/nr-XXXXXX";
    assert(mkdtemp(dir) && !chdir(dir));
    NRParts p={{"{}", "spawn", "combat", "end"},{2,5,6,3}}, q;
    size_t n;
    assert(NRSave("A",a,&p,&n) && NRSave("B",b,&p,&n));
    void *buf=NRLoad("A",a,&q);
    assert(buf && q.size[2]==6 && !memcmp(q.data[2],"combat",6));
    free(buf);
    assert(!NRLoad("A",b,&q));
    assert(!NRDelete("A") && !NRLoad("A",a,&q));
    buf=NRLoad("B",b,&q);
    assert(buf);
    free(buf);
    // Recompress a modified segment with a valid gzip CRC but stale SHA-256.
    unsigned char raw[256];
    gzFile gz=gzopen("B","rb");
    assert(gz);
    int len=gzread(gz,raw,sizeof raw);
    assert(len==108 && gzclose(gz)==Z_OK);
    assert(!memcmp(raw,"NR133341",8) && !memcmp(raw+60,"{}spawncombatend",16));
    raw[67]^=1;
    gz=gzopen("B","wb");
    assert(gz && gzwrite(gz,raw,len)==len && gzclose(gz)==Z_OK);
    assert(!NRLoad("B",b,&q));
    assert(NRSave("B",b,&p,&n));
    NRParts invalid=p;
    invalid.size[1]=0;
    assert(!NRSave("B",b,&invalid,&n));
    invalid.size[1]=UINT32_MAX;
    assert(!NRSave("B",b,&invalid,&n));
    buf=NRLoad("B",b,&q);
    assert(buf);
    free(buf);
    FILE *f=fopen("B","r+b");
    assert(f && !fseek(f,20,SEEK_SET));
    int c=fgetc(f);
    assert(!fseek(f,20,SEEK_SET) && fputc(c^1,f)!=EOF && !fclose(f));
    assert(!NRLoad("B",b,&q));
    assert(NRSave("B",b,&p,&n) && !truncate("B",n-1) && !NRLoad("B",b,&q));
    assert(!NRDelete("B") && !chdir("/") && !rmdir(dir));
}
