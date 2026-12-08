using System.Text;

namespace MauiTechInterview;

public sealed class LlamaEngine : IDisposable
{
    static bool _backendReady;
    IntPtr _model, _ctx, _vocab, _batch;

    /// <summary>Prompt length in tokens of the last Generate call (prefill size, drives TTFT).</summary>
    public int LastPromptTokens { get; private set; }

    public void Load(string modelPath, uint nCtx = 2048, int nThreads = 4)
    {
        if (!File.Exists(modelPath)) throw new FileNotFoundException("Model not found", modelPath);
        if (!_backendReady) { Native.llama_backend_init(); _backendReady = true; }

        _model = Native.shim_load_model(modelPath, 0);              // 0 = CPU only
        if (_model == IntPtr.Zero) throw new InvalidOperationException("Model load failed");
        _ctx = Native.shim_new_context(_model, nCtx, nThreads);
        if (_ctx == IntPtr.Zero) throw new InvalidOperationException("Context creation failed");
        _vocab = Native.llama_model_get_vocab(_model);
        _batch = Native.llama_batch_ext_init(_ctx);
    }

    // Iterators can't use pointers, so the unsafe work lives in helper methods.
    public IEnumerable<string> Generate(string prompt, int maxTokens, CancellationToken ct = default)
    {
        Native.llama_memory_clear(Native.llama_get_memory(_ctx), true);
        var sampler = Native.shim_new_sampler(0.7f, 40, 0.9f, 1234);
        var decoder = Encoding.UTF8.GetDecoder();   // a token can be half of a UTF-8 character
        var bytes = new byte[256];
        var chars = new char[256];
        try
        {
            int[] tokens = Tokenize(prompt);
            LastPromptTokens = tokens.Length;
            Decode(tokens, startPos: 0);            // prefill: this is what TTFT measures
            int pos = tokens.Length;

            for (int i = 0; i < maxTokens && !ct.IsCancellationRequested; i++)
            {
                int token = Native.llama_sampler_sample(sampler, _ctx, -1);   // -1 = last output
                if (Native.llama_vocab_is_eog(_vocab, token)) yield break;

                int n = TokenToBytes(token, bytes);
                int c = decoder.GetChars(bytes, 0, Math.Max(n, 0), chars, 0);
                if (c > 0) yield return new string(chars, 0, c);

                Decode([token], pos++);             // feed the new token back in
            }
        }
        finally { Native.llama_sampler_free(sampler); }
    }

    unsafe int[] Tokenize(string text)
    {
        var utf8 = Encoding.UTF8.GetBytes(text);
        var tokens = new int[utf8.Length + 8];
        int n;
        fixed (byte* t = utf8)
        fixed (int* tk = tokens)
            n = Native.llama_tokenize(_vocab, t, utf8.Length, tk, tokens.Length, true, true);
        if (n < 0) throw new InvalidOperationException("Tokenize failed");
        return tokens[..n];
    }

    unsafe void Decode(ReadOnlySpan<int> tokens, int startPos)
    {
        Native.llama_batch_ext_clear(_batch);
        for (int i = 0; i < tokens.Length; i++)
        {
            int idx = Native.llama_batch_ext_add_token(_batch, 0, tokens[i]);
            if (idx < 0) throw new InvalidOperationException($"Batch add failed: {idx}");
            int pos = startPos + i;
            Native.llama_batch_ext_set_pos(_batch, idx, &pos);
            Native.llama_batch_ext_set_output_logits(_batch, idx, i == tokens.Length - 1);
        }
        int rc = Native.llama_process(_ctx, Native.LLAMA_PROCESS_TYPE_DECODE, _batch);
        if (rc != 0) throw new InvalidOperationException($"llama_process returned {rc}");
    }

    unsafe int TokenToBytes(int token, byte[] buf)
    {
        fixed (byte* p = buf)
            return Native.llama_token_to_piece(_vocab, token, p, buf.Length, 0, false);
    }

    public void Dispose()
    {
        if (_batch != IntPtr.Zero) { Native.llama_batch_ext_free(_batch); _batch = IntPtr.Zero; }
        if (_ctx   != IntPtr.Zero) { Native.llama_free(_ctx);             _ctx   = IntPtr.Zero; }
        if (_model != IntPtr.Zero) { Native.llama_model_free(_model);     _model = IntPtr.Zero; }
    }
}