#version 460 core
#include <flutter/runtime_effect.glsl>
#include "cas.glsl"

uniform vec2 uSize;
uniform sampler2D uInput;
out vec4 fragColor;

void main() {
    // The filter samples the composited Flutter texture, not a raw GL Surface.
    vec2 uv = FlutterFragCoord().xy / uSize;
    vec2 dx = vec2(1.0 / uSize.x, 0.0);
    vec2 dy = vec2(0.0, 1.0 / uSize.y);
    vec4 center = texture(uInput, uv);
    vec3 rgb = cineDetail(
        texture(uInput, uv - dy).rgb, texture(uInput, uv - dx).rgb,
        center.rgb, texture(uInput, uv + dx).rgb, texture(uInput, uv + dy).rgb
    );
    fragColor = vec4(min(rgb, vec3(center.a)), center.a);
}
