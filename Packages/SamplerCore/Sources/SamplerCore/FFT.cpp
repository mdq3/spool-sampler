#include "FFT.hpp"

namespace sc {

FFT::~FFT() {
    if (setup_) vDSP_destroy_fftsetup(setup_);
}

void FFT::init(int n) {
    vDSP_Length bits = 0;
    while ((1 << bits) < n) ++bits;
    if (setup_ && bits == log2n_) return;
    if (setup_) vDSP_destroy_fftsetup(setup_);
    n_ = n;
    log2n_ = bits;
    setup_ = vDSP_create_fftsetup(log2n_, kFFTRadix2);
}

void FFT::run(float *re, float *im, FFTDirection dir) const {
    DSPSplitComplex x{re, im};
    vDSP_fft_zip(setup_, &x, 1, log2n_, dir);
}

void FFT::inverse(float *re, float *im) const {
    run(re, im, kFFTDirection_Inverse);
    const float s = 1.0f / (float)n_;
    vDSP_vsmul(re, 1, &s, re, 1, (vDSP_Length)n_);
    vDSP_vsmul(im, 1, &s, im, 1, (vDSP_Length)n_);
}

} // namespace sc
