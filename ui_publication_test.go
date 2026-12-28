package main

import (
	"os"
	"path/filepath"
	"testing"

	spec "github.com/highcard-dev/scroll"
)

// Catalog UIs must be rebuildable from the packaged source, including
// the private client of the multiplayer example.
func TestPackagedUIBuilds(t *testing.T) {
	for _, entry := range []struct{ name, project string }{{"spacedruids", "game"}, {"spacedruids-multiplayer", "client"}} {
		t.Run(entry.name, func(t *testing.T) {
			root := filepath.Join("scrolls", entry.name, "1.0.0")
			service := spec.New()
			def, err := service.Load(root)
			if err != nil {
				t.Fatal(err)
			}
			if def.UI == nil || def.Commands[def.UI.BuildCommand] == nil {
				t.Fatal("missing UI build command")
			}
			plan, err := service.Plan(t.Context(), def, os.DirFS(root), spec.PlanOptions{Strict: true})
			if err != nil {
				t.Fatal(err)
			}
			if err = plan.Diagnostics.Err(); err != nil {
				t.Fatal(err)
			}
			for _, file := range []string{"build.sh", "compile.sh", "Cargo.toml", "src/lib.rs", "src/view.openui"} {
				p := "data/" + def.UI.Volume + "/private/" + entry.project + "/" + file
				if _, err := os.Stat(filepath.Join(root, p)); err != nil || !plan.Includes(p) {
					t.Errorf("missing from Scroll: %s", p)
				}
			}
		})
	}
}
