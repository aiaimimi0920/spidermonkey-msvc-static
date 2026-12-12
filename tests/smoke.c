#include "mozjs.h"
#include <stdio.h>
#include <string.h>

/* 最终宿主拥有此符号；静态 shim 本身不提供实现。 */
bool mzGoNative(uintptr_t id, int32_t native, mz_call* call) {
    (void)id;
    (void)native;
    (void)call;
    return false;
}

int main(void) {
    const char* error = mz_init();
    if (error != NULL) {
        fprintf(stderr, "mz_init: %s\n", error);
        return 1;
    }
    mz_context* context = mz_context_new(1, 64u * 1024u * 1024u, 512u * 1024u, "en-US");
    if (context == NULL) {
        fprintf(stderr, "mz_context_new failed\n");
        return 2;
    }
    uint32_t global = mz_global_new(context, 0, "UTC");
    if (global == 0) {
        mz_context_free(context);
        fprintf(stderr, "mz_global_new failed\n");
        return 3;
    }
    const char* source = "1+1";
    mz_value result = {0};
    bool ok = mz_evaluate(context, global, source, strlen(source), "smoke.js", 1, &result);
    int status = 0;
    if (!ok || result.kind != MZ_NUMBER || result.number != 2.0) {
        fprintf(stderr, "mz_evaluate failed: ok=%d kind=%d number=%g\n",
                (int)ok, (int)result.kind, result.number);
        status = 4;
    }
    if (result.kind == MZ_STRING) mz_free(result.str);
    if (result.kind == MZ_HANDLE) mz_release(context, result.handle);
    mz_release(context, global);
    mz_context_free(context);
    if (status == 0) puts("PASS: mz_init -> context -> global -> 1+1 == 2");
    return status;
}
