// Walk cycle for the spider model, which has no skeleton.
// spider.gd works out, for every vertex, which leg it belongs to and stores it in the mesh:
//   CUSTOM0.xy = the leg's hip (pivot) on the ground plane (x, z)
//   CUSTOM0.z  = the leg's phase offset (0 or PI: two groups of four legs take turns)
//   CUSTOM0.w  = +1 right-side leg, -1 left-side leg, 0 = body (never moves)
//   UV2.x      = how much this vertex swings (0 at the hip -> 1 further out, so the leg bends there)
//   UV2.y      = how much it lifts (more towards the tip)
// Each leg swings forward/back around its hip and lifts while moving forward, like a real spider's
// alternating "tetrapod" gait. walk_phase/walk_amount are per-spider (instance uniforms).
shader_type spatial;

uniform sampler2D albedo_tex : source_color, filter_nearest_mipmap;
uniform float swing = 0.26;   // radians each leg swings forward and back
uniform float lift = 0.28;    // how high (model units) the tips lift
instance uniform float walk_phase = 0.0;
instance uniform float walk_amount = 0.0;   // 0 = standing still, 1 = full walk
uniform bool debug_legs = false;   // colour each leg differently (for checking the leg split)
varying vec3 leg_color;

void vertex() {
	// Debug colour: a different hue per leg (from its hip position), grey body, darker near the hip.
	float hue = atan(CUSTOM0.x, -CUSTOM0.y - 0.05) / 6.2832 + 0.5;
	leg_color = abs(CUSTOM0.w) < 0.5 ? vec3(0.5) : clamp(abs(mod(hue * 6.0 + vec3(0.0, 4.0, 2.0), 6.0) - 3.0) - 1.0, 0.0, 1.0);
	leg_color *= mix(0.35, 1.0, UV2.x);
	if (CUSTOM0.w != 0.0) {
		float t = walk_phase + CUSTOM0.z;
		// Rotate around the Y axis through the hip. Positive angles turn +X towards -Z (forward),
		// so the side sign makes both sides' legs step forward at the same point of the cycle.
		float a = CUSTOM0.w * swing * sin(t) * walk_amount * UV2.x;
		float c = cos(a);
		float s = sin(a);
		vec2 d = VERTEX.xz - CUSTOM0.xy;
		VERTEX.xz = CUSTOM0.xy + vec2(d.x * c + d.y * s, -d.x * s + d.y * c);
		NORMAL.xz = vec2(NORMAL.x * c + NORMAL.z * s, -NORMAL.x * s + NORMAL.z * c);
		// Lift only while the leg moves forward (when sin(t) is rising, cos(t) > 0).
		VERTEX.y += lift * max(0.0, cos(t)) * walk_amount * UV2.y;
	}
}

void fragment() {
	ALBEDO = debug_legs ? leg_color : texture(albedo_tex, UV).rgb;
	ROUGHNESS = 0.85;
}
