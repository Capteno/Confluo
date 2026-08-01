# Confluo

A small rhythm game made with Godot. Pick any song: the game listens to it, finds its beats, and turns them into notes.

![Screenshot](docs/screenshot.png)

## Play

Notes come from four sides towards the centre. Press the matching arrow key when a note fills its target.

Open the project with [Godot 4.8](https://godotengine.org) and press F5. Choose "Analyser une musique" to add your own MP3, OGG or WAV file. The interface is in French.

- Three difficulty levels, each with a star rating
- Gamepad support
- Run the calibration in the options if you use Bluetooth audio

## How it works

1. **Find the attacks.** A spectral flux (SuperFlux) detects where each sound starts.
2. **Fit a grid.** One steady tempo, split into quarter beats, is matched to the attacks.
3. **Write the notes.** The strongest sounds become notes, arranged in short patterns that come back with the music.

It works best with a steady tempo in 4/4.

## Credits

Font: [Unbounded](https://fonts.google.com/specimen/Unbounded), under the SIL Open Font License.
