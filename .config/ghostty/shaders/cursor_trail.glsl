// 四角差速弹性拖尾 Kitty cursor_trail_decay 0.05 0.2 手感
// 基于 sahaj-b/ghostty-cursor-shaders (cursor_warp.glsl)
// 1. 修正原版全局作用域引用 uniform 在部分 OpenGL 驱动编译失败；effectiveBlur 变量遮蔽
// 2. 增加动画结束早退 + 像素级 AABB 包围盒裁剪，跳过屏幕 99% 无关像素的 SDF 计算

// --- 可调参数 ---
const float DURATION = 0.20;               // 尾端收敛总时长（对齐 Kitty 0.2s）
const float TRAIL_SIZE = 0.75;             // 前沿时长 = DURATION * (1 - 0.75) = 0.05s（对齐 Kitty 0.05s）
const float THRESHOLD_MIN_DISTANCE = 1.5;  // 触发阈值（单位：光标高度倍数，避免单字输入闪烁）
const float BLUR = 1.5;                    // 边缘抗锯齿像素宽度
const float TRAIL_THICKNESS = 1.0;         // 纵向厚度比例
const float TRAIL_THICKNESS_X = 0.92;      // 横向厚度比例
const float TRAIL_OPACITY = 0.85;          // 拖尾最大不透明度
const float FADE_ENABLED = 1.0;            // 1.0 开启尾端渐隐，0.0 纯实心
const float FADE_EXPONENT = 2.2;           // 渐隐曲线指数（越小尾巴越饱满，越大越尖锐）

vec3 sRGBToLinear(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

// 指数型缓出（对齐 Kitty 物理指数衰减曲线，比原版 Circ 起始更柔顺无顿挫）
float ease(float x) {
    return 1.0 - pow(1.0 - x, 3.5);
}

float getSdfRectangle(in vec2 p, in vec2 xy, in vec2 b) {
    vec2 d = abs(p - xy) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

float seg(in vec2 p, in vec2 a, in vec2 b, inout float s, float d) {
    vec2 e = b - a;
    vec2 w = p - a;
    vec2 proj = a + e * clamp(dot(w, e) / dot(e, e), 0.0, 1.0);
    float segd = dot(p - proj, p - proj);
    d = min(d, segd);

    float c0 = step(0.0, p.y - a.y);
    float c1 = 1.0 - step(0.0, p.y - b.y);
    float c2 = 1.0 - step(0.0, e.x * w.y - e.y * w.x);
    float allCond = c0 * c1 * c2;
    float noneCond = (1.0 - c0) * (1.0 - c1) * (1.0 - c2);
    float flip = mix(1.0, -1.0, step(0.5, allCond + noneCond));
    s *= flip;
    return d;
}

float getSdfConvexQuad(in vec2 p, in vec2 v1, in vec2 v2, in vec2 v3, in vec2 v4) {
    float s = 1.0;
    float d = dot(p - v1, p - v1);

    d = seg(p, v1, v2, s, d);
    d = seg(p, v2, v3, s, d);
    d = seg(p, v3, v4, s, d);
    d = seg(p, v4, v1, s, d);

    return s * sqrt(d);
}

vec2 norm(vec2 value, float isPosition) {
    return (value * 2.0 - (iResolution.xy * isPosition)) / iResolution.y;
}

float antialiasing(float distance, float blurAmount) {
    return 1.0 - smoothstep(0.0, norm(vec2(blurAmount, blurAmount), 0.0).x, distance);
}

float getDurationFromDot(float dotVal, float durLead, float durSide, float durTrail) {
    float isLead = step(0.5, dotVal);
    float isSide = step(-0.5, dotVal) * (1.0 - isLead);
    float duration = mix(durTrail, durSide, isSide);
    return mix(duration, durLead, isLead);
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    #if !defined(WEB)
    fragColor = texture(iChannel0, fragCoord.xy / iResolution.xy);
    #endif

    // 1. 动画已结束时直接早退，省去空闲帧全屏计算
    float baseProgress = iTime - iTimeCursorChange;
    if (baseProgress < 0.0 || baseProgress >= DURATION) {
        return;
    }

    // 2. 像素级 AABB 裁剪：仅在旧光标与新光标构成的包围盒内计算 SDF
    float pad = max(BLUR, 2.0) + 4.0;
    vec2 aabbMin = vec2(
        min(iCurrentCursor.x, iPreviousCursor.x) - pad,
        min(iCurrentCursor.y - iCurrentCursor.w, iPreviousCursor.y - iPreviousCursor.w) - pad
    );
    vec2 aabbMax = vec2(
        max(iCurrentCursor.x + iCurrentCursor.z, iPreviousCursor.x + iPreviousCursor.z) + pad,
        max(iCurrentCursor.y, iPreviousCursor.y) + pad
    );
    if (fragCoord.x < aabbMin.x || fragCoord.x > aabbMax.x || fragCoord.y < aabbMin.y || fragCoord.y > aabbMax.y) {
        return;
    }

    vec2 vu = norm(fragCoord, 1.0);
    vec2 offsetFactor = vec2(-0.5, 0.5);

    vec4 currentCursor = vec4(norm(iCurrentCursor.xy, 1.0), norm(iCurrentCursor.zw, 0.0));
    vec4 previousCursor = vec4(norm(iPreviousCursor.xy, 1.0), norm(iPreviousCursor.zw, 0.0));

    vec2 centerCC = currentCursor.xy - (currentCursor.zw * offsetFactor);
    vec2 halfSizeCC = currentCursor.zw * 0.5;
    vec2 centerCP = previousCursor.xy - (previousCursor.zw * offsetFactor);

    float lineLength = distance(centerCC, centerCP);
    float minDist = currentCursor.w * THRESHOLD_MIN_DISTANCE;
    if (lineLength <= minDist) {
        return;
    }

    float sdfCurrentCursor = getSdfRectangle(vu, centerCC, halfSizeCC);

    float ccHalfH = currentCursor.w * 0.5;
    float ccCenterY = currentCursor.y - ccHalfH;
    float ccNewHalfH = ccHalfH * TRAIL_THICKNESS;
    float ccHalfW = currentCursor.z * 0.5;
    float ccCenterX = currentCursor.x + ccHalfW;
    float ccNewHalfW = ccHalfW * TRAIL_THICKNESS_X;

    vec2 ccTL = vec2(ccCenterX - ccNewHalfW, ccCenterY + ccNewHalfH);
    vec2 ccTR = vec2(ccCenterX + ccNewHalfW, ccCenterY + ccNewHalfH);
    vec2 ccBL = vec2(ccCenterX - ccNewHalfW, ccCenterY - ccNewHalfH);
    vec2 ccBR = vec2(ccCenterX + ccNewHalfW, ccCenterY - ccNewHalfH);

    float cpHalfH = previousCursor.w * 0.5;
    float cpCenterY = previousCursor.y - cpHalfH;
    float cpNewHalfH = cpHalfH * TRAIL_THICKNESS;
    float cpHalfW = previousCursor.z * 0.5;
    float cpCenterX = previousCursor.x + cpHalfW;
    float cpNewHalfW = cpHalfW * TRAIL_THICKNESS_X;

    vec2 cpTL = vec2(cpCenterX - cpNewHalfW, cpCenterY + cpNewHalfH);
    vec2 cpTR = vec2(cpCenterX + cpNewHalfW, cpCenterY + cpNewHalfH);
    vec2 cpBL = vec2(cpCenterX - cpNewHalfW, cpCenterY - cpNewHalfH);
    vec2 cpBR = vec2(cpCenterX + cpNewHalfW, cpCenterY - cpNewHalfH);

    const float DURATION_TRAIL = DURATION;
    const float DURATION_LEAD = DURATION * (1.0 - TRAIL_SIZE);
    const float DURATION_SIDE = (DURATION_LEAD + DURATION_TRAIL) * 0.5;

    vec2 moveVec = centerCC - centerCP;
    vec2 s = sign(moveVec);

    float dotTL = dot(vec2(-1.0,  1.0), s);
    float dotTR = dot(vec2( 1.0,  1.0), s);
    float dotBL = dot(vec2(-1.0, -1.0), s);
    float dotBR = dot(vec2( 1.0, -1.0), s);

    float durTL = getDurationFromDot(dotTL, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);
    float durTR = getDurationFromDot(dotTR, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);
    float durBL = getDurationFromDot(dotBL, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);
    float durBR = getDurationFromDot(dotBR, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);

    float isMovingRight = step(0.5, s.x);
    float isMovingLeft  = step(0.5, -s.x);

    float durRightRail = getDurationFromDot((dotTR + dotBR) * 0.5, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);
    float durLeftRail  = getDurationFromDot((dotTL + dotBL) * 0.5, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);

    float finalDurTL = mix(durTL, durLeftRail, isMovingLeft);
    float finalDurBL = mix(durBL, durLeftRail, isMovingLeft);
    float finalDurTR = mix(durTR, durRightRail, isMovingRight);
    float finalDurBR = mix(durBR, durRightRail, isMovingRight);

    vec2 vTL = mix(cpTL, ccTL, ease(clamp(baseProgress / finalDurTL, 0.0, 1.0)));
    vec2 vTR = mix(cpTR, ccTR, ease(clamp(baseProgress / finalDurTR, 0.0, 1.0)));
    vec2 vBR = mix(cpBR, ccBR, ease(clamp(baseProgress / finalDurBR, 0.0, 1.0)));
    vec2 vBL = mix(cpBL, ccBL, ease(clamp(baseProgress / finalDurBL, 0.0, 1.0)));

    float sdfTrail = getSdfConvexQuad(vu, vTL, vTR, vBR, vBL);

    vec2 fragVec = vu - centerCP;
    float fadeProgress = clamp(dot(fragVec, moveVec) / (dot(moveVec, moveVec) + 1e-6), 0.0, 1.0);

    vec4 trail = vec4(sRGBToLinear(iCurrentCursorColor.rgb), iCurrentCursorColor.a * TRAIL_OPACITY);

    float effectiveBlur = BLUR;
    if (BLUR < 2.5) {
        float isDiagonal = abs(s.x) * abs(s.y);
        effectiveBlur = mix(0.5, BLUR, isDiagonal);
    }
    float shapeAlpha = antialiasing(sdfTrail, effectiveBlur);

    if (FADE_ENABLED > 0.5) {
        trail.a *= pow(fadeProgress, FADE_EXPONENT);
    }

    vec4 newColor = mix(fragColor, vec4(trail.rgb, fragColor.a), trail.a * shapeAlpha);
    fragColor = mix(newColor, fragColor, step(sdfCurrentCursor, 0.0));
}
