shader_type canvas_item;
// Nappes de couleur lentes. Le centre reste sombre pour que les notes soient lisibles.

uniform float energy = 0.0; // volume de la musique, très lissé
uniform float heat = 0.0; // série en cours : les couleurs se réchauffent
uniform float flow = 0.0; // avancement du mouvement
uniform float aspect = 1.78;

void fragment() {
	vec2 p = (UV - 0.5) * vec2(aspect, 1.0);
	float a = 0.5 + 0.5 * sin(p.x * 3.0 + flow + 1.5 * sin(p.y * 2.5 + flow * 0.7));
	float b = 0.5 + 0.5 * sin(p.y * 3.5 - flow * 0.8 + 1.7 * sin(p.x * 2.0 + flow * 0.5));
	vec3 cool = mix(vec3(0.16, 0.24, 0.62), vec3(0.08, 0.46, 0.50), a);
	vec3 warm = mix(vec3(0.46, 0.16, 0.72), vec3(0.72, 0.18, 0.46), b);
	float edge = smoothstep(0.22, 1.0, length(p));
	float light = edge * (0.12 + 0.75 * energy) * (0.35 + 0.65 * a * b + 0.3 * b);
	// Un bruit infime évite les bandes visibles dans les dégradés sombres.
	float grain = (fract(sin(dot(FRAGCOORD.xy, vec2(12.9898, 78.233))) * 43758.5) - 0.5) / 255.0;
	COLOR = vec4(vec3(0.078, 0.086, 0.122) + mix(cool, warm, 0.75 * heat) * light + grain, 1.0);
}
