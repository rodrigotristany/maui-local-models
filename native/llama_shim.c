#include "llama.h"

// Hides the large structs passed by value. C# only sees simple parameters.
struct llama_model * shim_load_model(const char * path, int32_t n_gpu_layers) {
    struct llama_model_params p = llama_model_default_params();
    p.n_gpu_layers = n_gpu_layers;
    return llama_model_load_from_file(path, p);
}

struct llama_context * shim_new_context(struct llama_model * model, uint32_t n_ctx, int32_t n_threads) {
    struct llama_context_params p = llama_context_default_params();
    p.n_ctx = n_ctx;
    p.n_batch = n_ctx;
    p.n_threads = n_threads;
    p.n_threads_batch = n_threads;
    return llama_init_from_model(model, p);
}

struct llama_sampler * shim_new_sampler(float temp, int32_t top_k, float top_p, uint32_t seed) {
    struct llama_sampler * s = llama_sampler_chain_init(llama_sampler_chain_default_params());
    llama_sampler_chain_add(s, llama_sampler_init_top_k(top_k));
    llama_sampler_chain_add(s, llama_sampler_init_top_p(top_p, 1));
    llama_sampler_chain_add(s, llama_sampler_init_temp(temp));
    llama_sampler_chain_add(s, llama_sampler_init_dist(seed));
    return s;
}