using System.Runtime.InteropServices;

namespace MauiTechInterview;

internal static unsafe partial class Native
{
    const string Llama = "llama";       // -> libllama.so
    const string Shim  = "llama_shim";  // -> libllama_shim.so

    // --- Shim (hides structs passed by value)
    [LibraryImport(Shim, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial IntPtr shim_load_model(string path, int nGpuLayers);
    [LibraryImport(Shim)] internal static partial IntPtr shim_new_context(IntPtr model, uint nCtx, int nThreads);
    [LibraryImport(Shim)] internal static partial IntPtr shim_new_sampler(float temp, int topK, float topP, uint seed);

    // --- Lifetime
    [LibraryImport(Llama)] internal static partial void llama_backend_init();
    [LibraryImport(Llama)] internal static partial void llama_model_free(IntPtr model);
    [LibraryImport(Llama)] internal static partial void llama_free(IntPtr ctx);
    [LibraryImport(Llama)] internal static partial IntPtr llama_model_get_vocab(IntPtr model);
    [LibraryImport(Llama)] internal static partial IntPtr llama_get_memory(IntPtr ctx);
    [LibraryImport(Llama)] internal static partial void llama_memory_clear(IntPtr mem, [MarshalAs(UnmanagedType.U1)] bool data);

    // --- Tokens
    [LibraryImport(Llama)]
    internal static partial int llama_tokenize(IntPtr vocab, byte* text, int textLen, int* tokens, int nTokensMax,
        [MarshalAs(UnmanagedType.U1)] bool addSpecial, [MarshalAs(UnmanagedType.U1)] bool parseSpecial);
    [LibraryImport(Llama)]
    internal static partial int llama_token_to_piece(IntPtr vocab, int token, byte* buf, int length, int lstrip,
        [MarshalAs(UnmanagedType.U1)] bool special);
    [LibraryImport(Llama)] [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool llama_vocab_is_eog(IntPtr vocab, int token);

    // --- Batch (new opaque API) + process
    [LibraryImport(Llama)] internal static partial IntPtr llama_batch_ext_init(IntPtr ctx);
    [LibraryImport(Llama)] internal static partial void llama_batch_ext_free(IntPtr batch);
    [LibraryImport(Llama)] internal static partial void llama_batch_ext_clear(IntPtr batch);
    [LibraryImport(Llama)] internal static partial int llama_batch_ext_add_token(IntPtr batch, int seqId, int token);
    [LibraryImport(Llama)] [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool llama_batch_ext_set_pos(IntPtr batch, int idx, int* pos);
    [LibraryImport(Llama)] [return: MarshalAs(UnmanagedType.U1)]
    internal static partial bool llama_batch_ext_set_output_logits(IntPtr batch, int idx, [MarshalAs(UnmanagedType.U1)] bool value);

    internal const int LLAMA_PROCESS_TYPE_DECODE = 1;
    [LibraryImport(Llama)] internal static partial int llama_process(IntPtr ctx, int type, IntPtr batch);

    // --- Sampling
    [LibraryImport(Llama)] internal static partial int llama_sampler_sample(IntPtr smpl, IntPtr ctx, int idx);
    [LibraryImport(Llama)] internal static partial void llama_sampler_free(IntPtr smpl);
}