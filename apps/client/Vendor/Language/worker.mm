#import <Foundation/Foundation.h>
#include "llama.h"
#include <vector>
#include <sys/resource.h>
#include <mach/mach.h>

static llama_model *model;
static llama_context *ctx;
static NSString *device;
static double now() { return NSProcessInfo.processInfo.systemUptime; }

static void unload() {
    if (ctx) llama_free(ctx);
    if (model) llama_model_free(model);
    ctx = nullptr;
    model = nullptr;
}

static NSDictionary *respond(NSDictionary *request) {
    NSString *op = request[@"op"];
    if ([op isEqual:@"unload"] || [op isEqual:@"shutdown"]) unload();
    if (![op isEqual:@"generate"] && ![op isEqual:@"load"])
        return @{@"device": ctx ? device : @"idle"};
    double load = 0;
    if (!ctx) {
        double start = now();
        NSString *path = request[@"model"];
        uint64_t size = [[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil] fileSize];
        if (NSProcessInfo.processInfo.physicalMemory < size + (2ULL << 30)) return @{@"error":@"memory"};
        auto mp = llama_model_default_params();
        bool gpu = [request[@"metal"] boolValue] && llama_supports_gpu_offload();
        mp.n_gpu_layers = gpu ? 999 : 0;
        device = gpu ? @"Metal" : @"CPU";
        model = llama_model_load_from_file(path.fileSystemRepresentation, mp);
        if (!model) return @{@"error":@"load"};
        auto cp = llama_context_default_params();
        cp.n_ctx = 8192;
        cp.n_batch = 512;
        cp.offload_kqv = gpu;
        cp.op_offload = gpu;
        ctx = llama_init_from_model(model, cp);
        if (!ctx) { unload(); return @{@"error":@"memory"}; }
        load = now() - start;
    }
    if ([op isEqual:@"load"]) return @{@"load":@(load), @"device":device};
    double start = now(), first = 0;
    NSData *prompt = [request[@"prompt"] dataUsingEncoding:NSUTF8StringEncoding];
    const auto *vocab = llama_model_get_vocab(model);
    std::vector<llama_token> tokens(8192);
    int n = llama_tokenize(vocab, (const char *)prompt.bytes, (int)prompt.length, tokens.data(), 8192, false, true);
    if (n <= 0 || n > 7600) return @{@"error":@"length"};
    llama_memory_clear(llama_get_memory(ctx), true);
    for (int i=0; i<n; i+=512) {
        if (llama_decode(ctx, llama_batch_get_one(tokens.data()+i, std::min(n-i,512))))
            return @{@"error":@"decode"};
    }
    auto sampler = llama_sampler_init_greedy();
    NSMutableData *result = [NSMutableData data];
    int count = 0;
    bool complete = false;
    for (; count < std::min(8192-n, n*2); count++) {
        llama_token token = llama_sampler_sample(sampler, ctx, -1);
        if (llama_vocab_is_eog(vocab, token)) { complete = true; break; }
        char piece[1024];
        int size = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
        if (size <= 0 || size > sizeof(piece)) break;
        [result appendBytes:piece length:size];
        if (!count) first = now()-start;
        if (llama_decode(ctx, llama_batch_get_one(&token, 1))) break;
    }
    llama_sampler_free(sampler);
    if (!complete) return @{@"error":@"length"};
    double elapsed = now()-start;
    struct rusage usage = {};
    getrusage(RUSAGE_SELF, &usage);
    NSString *text = [[NSString alloc] initWithData:result encoding:NSUTF8StringEncoding];
    return @{@"text":text ?: @"", @"device":device, @"load":@(load), @"elapsed":@(elapsed),
             @"first":@(first), @"speed":@(count/std::max(0.001,elapsed-first)), @"peak":@(usage.ru_maxrss)};
}

// One pipe per process. Cancellation terminates the isolated worker, including
// during a blocking Metal call. EOF releases the model when the parent exits.
int main() {
    llama_backend_init();
    char *line = nullptr;
    size_t capacity = 0;
    ssize_t length;
    while ((length = getline(&line, &capacity, stdin)) > 0) @autoreleasepool {
        NSData *data = [NSData dataWithBytesNoCopy:line length:length freeWhenDone:NO];
        NSDictionary *request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![request isKindOfClass:NSDictionary.class]) break;
        NSMutableDictionary *reply = [respond(request) mutableCopy];
        reply[@"id"] = request[@"id"] ?: @"";
        NSData *json = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
        fwrite(json.bytes, 1, json.length, stdout);
        putchar('\n');
        fflush(stdout);
        if ([request[@"op"] isEqual:@"shutdown"]) break;
    }
    free(line);
    unload();
    llama_backend_free();
}
