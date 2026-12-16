/* sptest: 采样 IP+SP，测 syscall 入口帧大小 (top - SP) */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <sys/syscall.h>
#include <sys/mman.h>
#include <linux/perf_event.h>
#include <stdint.h>
#include <stdarg.h>
#include <dlfcn.h>

static int (*p_logprint)(int, const char *, const char *, ...) = 0;
static void lg(const char *fmt, ...) {
  char b[300]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
  if (p_logprint) p_logprint(4, "sptest", "%s", b);
}

__attribute__((constructor))
static void main_(void) {
  void *h = dlopen("liblog.so", RTLD_NOW);
  if (h) p_logprint = (int (*)(int, const char *, const char *, ...))dlsym(h, "__android_log_print");
  struct perf_event_attr pe; memset(&pe,0,sizeof pe);
  pe.type=PERF_TYPE_SOFTWARE; pe.size=sizeof pe;
  pe.config=PERF_COUNT_SW_CPU_CLOCK;
  pe.sample_period=2000;
  pe.sample_type=PERF_SAMPLE_IP|PERF_SAMPLE_REGS_INTR;
  pe.sample_regs_intr=(1ULL<<31);
  pe.exclude_user=1; pe.wakeup_events=1;
  int fd=syscall(SYS_perf_event_open,&pe,0,-1,-1,0);
  if(fd<0){ lg("open errno=%d",errno); return; }
  size_t pg=4096, dsz=pg*16;
  char *base=mmap(NULL,pg+dsz,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
  if(base==MAP_FAILED){ lg("mmap err"); return; }
  struct perf_event_mmap_page *meta=(void*)base; char *data=base+pg;
  uint64_t ips[64], sps[64]; int cnt[64]; int n=0;
  for(int c=0;c<400;c++){
    for(int i=0;i<500;i++) syscall(SYS_getpid);
    __sync_synchronize();
    unsigned long head=meta->data_head, tail=meta->data_tail;
    while(tail<head){
      struct perf_event_header *hh=(void*)(data+(tail%dsz));
      struct perf_event_header hdr; memcpy(&hdr,hh,sizeof hdr);
      if(hdr.size<sizeof hdr) break;
      if(hdr.type==PERF_RECORD_SAMPLE){
        uint64_t ip=*(uint64_t*)(hh+1);
        uint64_t sp=*(uint64_t*)((char*)(hh+1)+16);
        if((sp>>48)==0xffff && (sp>>40)==0xffffff){
          int k; for(k=0;k<n;k++) if(ips[k]==ip && sps[k]==sp) break;
          if(k==n && n<64){ ips[n]=ip;sps[n]=sp;cnt[n]=1;n++; }
          else if(k<n) cnt[k]++;
        }
      }
      tail+=hdr.size;
    }
    meta->data_tail=tail;
  }
  lg("n=%d",n);
  for(int k=0;k<n;k++){
    uint64_t top=(sps[k] & ~0x3FFFULL)+0x4000;
    lg("ip=%016lx sp=%016lx top-sp=%lx cnt=%d",ips[k],sps[k],top-sps[k],cnt[k]);
  }
}
