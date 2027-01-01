// One model per process. Length-prefixed packets keep audio and prompts out of argv and logs.
#import <Foundation/Foundation.h>
#import <zlib.h>
#if QWEN
#include "speech.h"
#elif SENSE
#include "c-api.h"
#else
#include "tinyasr.h"
static NSData *inflateFile(const char *path) {
    gzFile f = gzopen(path,"rb");
    if (!f) return nil;
    NSMutableData *data = [NSMutableData data];
    unsigned char block[65536];
    int n;
    while ((n = gzread(f,block,sizeof block)) > 0) [data appendBytes:block length:n];
    return gzclose(f) == Z_OK && n == 0 ? data : nil;
}
#endif

static BOOL sendText(NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t n = (uint32_t)data.length;
    return fwrite(&n,4,1,stdout)==1 && fwrite(data.bytes,1,n,stdout)==n && fflush(stdout)==0;
}
static NSData *packet(uint32_t limit) {
    uint32_t n;
    if (fread(&n,4,1,stdin)!=1 || n>limit) return nil;
    NSMutableData *buf = [NSMutableData dataWithLength:n];
    return fread(buf.mutableBytes,1,n,stdin)==n ? buf : nil;
}

int main(int argc, char **argv) {
    if (argc!=6) return 1;
    @autoreleasepool {
#if QWEN
        speech_model *m = NULL;
        speech_load_params *params = NULL;
        if (speech_load_params_new(&params) || speech_load_params_set_device(params,argv[3]) ||
            speech_load_params_set_threads(params,4) || speech_model_load(argv[1],params,&m)) return 2;
        speech_load_params_free(params);
#elif SENSE
        SherpaOnnxOfflineRecognizerConfig cfg = {0};
        cfg.feat_config.sample_rate=16000;
        cfg.feat_config.feature_dim=80;
        cfg.model_config.sense_voice=(SherpaOnnxOfflineSenseVoiceModelConfig){argv[1],argv[4],1};
        cfg.model_config.tokens=argv[2];
        cfg.model_config.num_threads=4;
        cfg.model_config.provider="cpu";
        cfg.decoding_method="greedy_search";
        const SherpaOnnxOfflineRecognizer *m=SherpaOnnxCreateOfflineRecognizer(&cfg);
        if (!m) return 2;
#else
        char err[512]={0};
        tinyasr_models *m;
        @autoreleasepool {
            NSData *a=inflateFile(argv[1]), *v=inflateFile(argv[2]);
            if (!a || !v) return 2;
            m=tinyasr_load(a.bytes,a.length,v.bytes,v.length,err,sizeof err);
            if (!m) return 2;
        }
#endif
        if (!sendText(@"ready")) return 3;
        for (;;) @autoreleasepool {
            NSData *audio=packet(512*1024*1024);
            if (!audio) break;
            NSData *hint=packet(65536);
            if (!hint || audio.length%4) return 4;
            const float *pcm=audio.bytes;
            size_t count=audio.length/4;
#if QWEN
            speech_request *r=NULL;
            NSString *prompt=[[NSString alloc] initWithData:hint encoding:NSUTF8StringEncoding];
            if (speech_request_new(m,&r) || speech_request_set_audio(r,pcm,count,16000) ||
                speech_request_set_string(r,SPEECH_OPT_LANGUAGE,argv[4]) ||
                (prompt.length && speech_request_set_string(r,SPEECH_OPT_PROMPT,prompt.UTF8String)) ||
                speech_transcribe(r)) return 5;
            const speech_result *out=speech_request_result(r);
            if (!out || speech_result_stop(out)!=SPEECH_STOP_COMPLETE || !sendText(@(speech_result_text(out)))) return 5;
            speech_request_free(r);
#elif SENSE
            const SherpaOnnxOfflineStream *s=SherpaOnnxCreateOfflineStream(m);
            if (!s) return 5;
            SherpaOnnxAcceptWaveformOffline(s,16000,pcm,(int)count);
            SherpaOnnxDecodeOfflineStream(m,s);
            const SherpaOnnxOfflineRecognizerResult *out=SherpaOnnxGetOfflineStreamResult(s);
            if (!out || !sendText(@(out->text))) return 5;
            SherpaOnnxDestroyOfflineRecognizerResult(out);
            SherpaOnnxDestroyOfflineStream(s);
#else
            tinyasr_file *f=tinyasr_file_new(m,"zh-Hans",atoi(argv[5]),err,sizeof err);
            if (!f) return 5;
            NSMutableString *text=[NSMutableString string];
            size_t pos=0;
            for (;;) {
                BOOL end=pos==count;
                if (end) tinyasr_file_finish(f);
                else {
                    size_t n=MIN(count-pos,80000);
                    tinyasr_file_push(f,pcm+pos,n);
                    pos+=n;
                }
                const char *json;
                while ((json=tinyasr_file_next(f))) {
                    NSData *data=[NSData dataWithBytes:json length:strlen(json)];
                    NSArray *words=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    if (!words) return 5;
                    for (NSDictionary *word in words) {
                        if (text.length && ![word[@"join"] boolValue]) [text appendString:@" "];
                        [text appendString:word[@"text"]];
                    }
                }
                if (end) break;
            }
            tinyasr_file_free(f);
            if (!sendText(text)) return 5;
#endif
        }
    }
    return 0;
}
