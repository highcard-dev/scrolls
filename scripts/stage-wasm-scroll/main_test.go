package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestStagePreservesGameAndUIPaths(t *testing.T) {
	dir := t.TempDir()
	files := map[string]string{
		"data/world/save.dat":   "existing world",
		"private/dist/app.wasm": "private guest",
		"public/dist/app.wasm":  "public guest",
		"scroll.yaml": `

name: example
desc: Example
version: 1.0.0
app_version: "1"
chunks:
- name: installer-generated-launcher
  path: launcher
- name: saves
  path: world
  skip_update: true
  chunks:
  - name: existing-saves
    path: '*.dat'
  - name: installer-generated-mods
    path: mods
- name: private-ui
  path: private
commands:
  start:
    procedures:
    - image: alpine
      mounts:
      - path: /server
      - path: /root
        sub_path: .
ui:
  wasm: private/dist/app.wasm
  assets: [public/dist/app.wasm]
`,
	}
	for name, content := range files {
		target := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(target, []byte(content), 0644); err != nil {
			t.Fatal(err)
		}
	}
	if err := stage(dir, "7Gi"); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"data/world/save.dat", "private/dist/app.wasm", "public/dist/app.wasm"} {
		actual, err := os.ReadFile(filepath.Join(dir, "data/data", name))
		if err != nil || string(actual) != files[name] {
			t.Fatalf("migrated file %s: %q, %v", name, actual, err)
		}
	}
	actual, err := os.ReadFile(filepath.Join(dir, "scroll.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	for _, expected := range []string{"size: 7Gi", "volume: data", "sub_path: data", "skip_update: true", "wasm: private/dist/app.wasm"} {
		if !strings.Contains(string(actual), expected) {
			t.Fatalf("missing %q in %s", expected, actual)
		}
	}
	if !strings.Contains(string(actual), "name: existing-saves") || !strings.Contains(string(actual), "installer-generated-") {
		t.Fatalf("preserve declared chunks for the shared planner: %s", actual)
	}
}
