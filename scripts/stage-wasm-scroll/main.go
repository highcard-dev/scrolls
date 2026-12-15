package main

import (
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/highcard-dev/scroll"
)

// stage converts a disposable catalog release directory to the named-volume
// layout used by the runtime. The volume includes the same game and UI paths
// as the former single PVC.
func stage(dir, size string) error {
	manifest := filepath.Join(dir, "scroll.yaml")
	svc := scroll.New()
	def, err := svc.Load(dir)
	if err != nil {
		return err
	}
	if def.Volumes != nil {
		return fmt.Errorf("catalog source already has named volumes: %s", dir)
	}
	for _, cmd := range def.Commands {
		if cmd == nil {
			return fmt.Errorf("missing command")
		}
		for _, proc := range cmd.Procedures {
			if proc == nil {
				return fmt.Errorf("missing procedure")
			}
			for i := range proc.Mounts {
				mount := &proc.Mounts[i]
				if mount.Volume != "" {
					return fmt.Errorf("unexpected volume %q", mount.Volume)
				}
				mount.Volume = "data"
				raw := mount.SubPath
				cleaned := path.Clean(strings.TrimPrefix(raw, "/"))
				switch {
				case raw == "":
					mount.SubPath = "data"
				case cleaned == ".":
					mount.SubPath = ""
				case cleaned == ".." || strings.HasPrefix(cleaned, "../"):
					return fmt.Errorf("mount escapes volume: %s", raw)
				case cleaned == "data" || strings.HasPrefix(cleaned, "data/"):
					mount.SubPath = cleaned
				default:
					mount.SubPath = path.Join("data", cleaned)
				}
			}
		}
	}
	game := &scroll.Chunks{Name: "game-data", Path: "data"}
	for _, chunk := range def.Chunks {
		if chunk == nil {
			return fmt.Errorf("missing game chunk")
		}
		if chunk.Path != "private" && chunk.Path != "public" {
			game.Chunks = append(game.Chunks, chunk)
		}
	}
	def.Chunks = nil
	chunks := []*scroll.Chunks{game}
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
			chunks = append(chunks, &scroll.Chunks{Name: name + "-ui", Path: name})
		}
	}
	if err := os.Mkdir(filepath.Join(dir, "data"), 0755); err != nil {
		return err
	}
	if err := os.Rename(temp, filepath.Join(dir, "data", "data")); err != nil {
		return err
	}
	def.Volumes = map[string]scroll.Volume{"data": {Size: size, Chunks: chunks}}
	if def.UI != nil {
		def.UI.Volume = "data"
	}
	if err := svc.Validate(def).Err(); err != nil {
		return err
	}
	next, err := svc.Marshal(def)
	if err != nil {
		return err
	}
	return os.WriteFile(manifest, next, 0644)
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
