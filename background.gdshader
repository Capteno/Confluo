shader_type canvas_item;
// Nappes de couleur lentes, et voiles de lumière sur les bords dont le contour suit le son.
// Le centre reste sombre pour que les notes soient lisibles.

const int BANDS = 20;

uniform float energy = 0.0; // volume de la musique, très lissé
uniform float heat = 0.0; // série en cours : les couleurs se réchauffent
uniform float flow = 0.0; // avancement du mouvement
uniform float aspect = 1.78;
uniform float levels[BANDS]; // force de chaque fréquence, graves en premier

float level(int i) {
	return levels[clamp(i, 0, BANDS - 1)];
}

// Courbe très lisse (B-spline cubique) le long des fréquences, de bas (0) en haut (1).
float level_at(float height) {
	float x = clamp(height, 0.0, 1.0) * float(BANDS - 1);
	int i = int(floor(x));
	float t = x - float(i);
	float r = 1.0 - t;
	return (r * r * r * level(i - 1) + (3.0 * t * t * t - 6.0 * t * t + 4.0) * level(i)
			+ (3.0 * r * r * r - 6.0 * r * r + 4.0) * level(i + 1) + t * t * t * level(i + 2)) / 6.0;
}

vec3 tint(float a, float b) {
	vec3 cool = mix(vec3(0.16, 0.26, 0.95), vec3(0.04, 0.68, 0.72), a);
	vec3 warm = mix(vec3(0.50, 0.14, 0.95), vec3(0.98, 0.18, 0.52), b);
	return mix(cool, warm, clamp(0.25 * b + 0.75 * heat, 0.0, 1.0));
}

void fragment() {
	vec2 p = (UV - 0.5) * vec2(aspect, 1.0);
	float a = 0.5 + 0.5 * sin(p.x * 3.0 + flow + 1.5 * sin(p.y * 2.5 + flow * 0.7));
	float b = 0.5 + 0.5 * sin(p.y * 3.5 - flow * 0.8 + 1.7 * sin(p.x * 2.0 + flow * 0.5));
	float edge = smoothstep(0.18, 0.95, length(p));
	float light = edge * (0.16 + 0.95 * energy) * (0.3 + 0.5 * a * b + 0.45 * b);
	vec3 color = vec3(0.070, 0.076, 0.112) + tint(a, b) * light;

	// Trois voiles superposés de chaque côté, bordés d'un filament lumineux.
	float side = sign(p.x);
	float from_edge = 0.5 * aspect - abs(p.x);
	float height = 1.0 - UV.y;
	for (int k = 0; k < 3; k++) {
		float n = float(k);
		float drift = 0.05 * sin(height * (5.0 + 2.0 * n) + side * (1.0 + n) + flow * (1.6 - 0.4 * n));
		float width = 0.03 + 0.035 * n + (0.16 + 0.055 * n) * level_at(height + drift) + 0.25 * drift;
		float gap = from_edge - width;
		float veil = smoothstep(0.0, -max(width, 0.02), gap) * 0.10 + exp(-max(-gap, 0.0) * 22.0) * step(gap, 0.0) * 0.20;
		float filament = exp(-abs(gap) * 260.0) * 0.55 + exp(-abs(gap) * 45.0) * 0.16;
		vec3 hue = tint(0.5 + 0.5 * sin(height * 4.0 + n * 1.3 + flow), 0.5 + 0.5 * cos(height * 3.0 - n * 1.7 - flow * 0.6));
		color += hue * (veil + filament) * (1.0 - 0.25 * n) * (0.35 + 0.9 * energy);
	}

	// Un bruit infime évite les bandes visibles dans les dégradés sombres.
	float grain = (fract(sin(dot(FRAGCOORD.xy, vec2(12.9898, 78.233))) * 43758.5) - 0.5) / 255.0;
	COLOR = vec4(color + grain, 1.0);
}
