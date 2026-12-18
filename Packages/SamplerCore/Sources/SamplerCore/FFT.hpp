#pragma once
// In-place complex FFT on split real/imaginary arrays, a power-of-two size, on Accelerate's vDSP (used by the echo and
// click cancellers).

#include <Accelerate/Accelerate.h>

namespace sc {

class FFT {
public:
    FFT() = default;
    ~FFT();
    FFT(const FFT &) = delete;
    FFT &operator=(const FFT &) = delete;

    /// Sets the size (a power of two). Allocates: not on the audio thread.
    void init(int n);
    /// Forward (e^-i), unscaled.
    void forward(float *re, float *im) const { run(re, im, kFFTDirection_Forward); }
    /// Inverse, scaled by 1/n.
    void inverse(float *re, float *im) const;

private:
    void run(float *re, float *im, FFTDirection dir) const;
    int n_ = 0;
    vDSP_Length log2n_ = 0;
    FFTSetup setup_ = nullptr;
};

} // namespace sc
