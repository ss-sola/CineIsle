// Adapted from AMD FidelityFX CAS, ffx_cas.h (sharpen-only, five taps).
// Copyright (c) 2017-2019 Advanced Micro Devices, Inc. All rights reserved.
// -------
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation
// files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy,
// modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
// Software is furnished to do so, subject to the following conditions:
// -------
// The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
// Software.
// -------
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
// WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE AUTHORS OR
// COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
// ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

vec3 cineDetail(vec3 n, vec3 w, vec3 c, vec3 e, vec3 s) {
    vec3 lo = min(c, min(min(n, s), min(w, e)));
    vec3 hi = max(c, max(max(n, s), max(w, e)));
    // Use one weight for all channels to keep neutral edges neutral.
    vec3 y = vec3(0.2126, 0.7152, 0.0722);
    float peak = dot(hi, y);
    float amp = clamp(min(dot(lo, y), 1.0 - peak) / max(peak, 0.001), 0.0, 1.0);
    float weight = -sqrt(amp) / 6.5;
    vec3 sharp = (c + weight * (n + w + e + s)) / (1.0 + 4.0 * weight);
    // Suppress noise in near-flat areas and limit halos on compressed video.
    float gain = smoothstep(0.012, 0.075, dot(hi - lo, y));
    return clamp(mix(c, sharp, gain), max(lo - 0.016, 0.0), min(hi + 0.016, 1.0));
}
