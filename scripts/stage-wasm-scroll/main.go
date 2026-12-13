package main

import (
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"

	"gopkg.in/yaml.v3"
)

// stage converts a disposable catalog release directory to the named-volume
// layout used by the runtime. The volume includes the same game and UI paths
// as the former single PVC.
func stage(dir, size string) error {
	manifest := filepath.Join(dir, "scroll.yaml")
	raw, err := os.ReadFile(manifest)
	if err != nil {
		return err
	}
	var scroll map[string]any
	if err := yaml.Unmarshal(raw, &scroll); err != nil {
		return err
	}
	if scroll["volumes"] != nil {
		return fmt.Errorf("expected a legacy single-volume Scroll at %s", dir)
	}
	commands, ok := scroll["commands"].(map[string]any)
	if !ok {
		return fmt.Errorf("missing commands in %s", manifest)
	}
	for _, command := range commands {
		if err := migrateMounts(command); err != nil {
			return err
		}
	}

	delete(scroll, "keepAlivePPM")
	gameData := map[string]any{"name": "game-data", "path": "data"}
	if chunks, ok := scroll["chunks"].([]any); ok {
		var gameChunks []any
		for _, chunk := range chunks {
			fields, ok := chunk.(map[string]any)
			if !ok {
				return fmt.Errorf("invalid legacy chunk in %s", manifest)
			}
			if fields["path"] != "private" && fields["path"] != "public" {
				gameChunks = append(gameChunks, chunk)
			}
		}
		if len(gameChunks) > 0 {
			gameData["chunks"] = gameChunks
		}
	}
	chunks := []any{gameData}
	delete(scroll, "chunks")

	temp, err := os.MkdirTemp(dir, ".volume-")
	if err != nil {
		return err
	}
	for _, name := range []string{"data", "private", "public"} {
		source := filepath.Join(dir, name)
		target := filepath.Join(temp, name)
		if _, err := os.Stat(source); os.IsNotExist(err) {
			if name == "data" {
				if err := os.Mkdir(target, 0755); err != nil {
					return err
				}
			}
			continue
		} else if err != nil {
			return err
		}
		if err := os.Rename(source, target); err != nil {
			return err
		}
		if name != "data" {
			chunks = append(chunks, map[string]any{"name": name + "-ui", "path": name})
		}
	}
	if err := os.Mkdir(filepath.Join(dir, "data"), 0755); err != nil {
		return err
	}
	if err := os.Rename(temp, filepath.Join(dir, "data", "data")); err != nil {
		return err
	}
	scroll["volumes"] = map[string]any{"data": map[string]any{"size": size, "chunks": chunks}}
	if ui, ok := scroll["ui"].(map[string]any); ok {
		private, ok := ui["private"].(map[string]any)
		if !ok {
			return fmt.Errorf("missing private UI in %s", manifest)
		}
		private["volume"] = "data"
		scroll["ui"] = private
	}

	next, err := yaml.Marshal(scroll)
	if err != nil {
		return err
	}
	return os.WriteFile(manifest, next, 0644)
}

func migrateMounts(command any) error {
	fields, ok := command.(map[string]any)
	if !ok {
		return fmt.Errorf("invalid Scroll command")
	}
	procedures, ok := fields["procedures"].([]any)
	if !ok {
		return fmt.Errorf("missing Scroll procedures")
	}
	for _, value := range procedures {
		procedure, ok := value.(map[string]any)
		if !ok {
			return fmt.Errorf("invalid Scroll procedure")
		}
		mounts, _ := procedure["mounts"].([]any)
		for _, value := range mounts {
			mount, ok := value.(map[string]any)
			if !ok || mount["volume"] != nil {
				return fmt.Errorf("expected an unnamed legacy mount")
			}
			mount["volume"] = "data"
			raw, _ := mount["sub_path"].(string)
			cleaned := path.Clean(strings.TrimPrefix(raw, "/"))
			switch {
			case raw == "":
				mount["sub_path"] = "data"
			case cleaned == ".":
				delete(mount, "sub_path")
			case cleaned == ".." || strings.HasPrefix(cleaned, "../"):
				return fmt.Errorf("legacy mount escapes volume: %s", raw)
			case cleaned == "data" || strings.HasPrefix(cleaned, "data/"):
				mount["sub_path"] = cleaned
			default:
				mount["sub_path"] = path.Join("data", cleaned)
			}
		}
	}
	return nil
}

func main() {
	if len(os.Args) != 3 || os.Args[2] == "" {
		fmt.Fprintln(os.Stderr, "usage: stage-wasm-scroll staged-directory volume-size")
		os.Exit(2)
	}
	if err := stage(os.Args[1], os.Args[2]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
