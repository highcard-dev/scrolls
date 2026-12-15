package main

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/highcard-dev/scroll"
)

func TestFindLegacyRuntimeTemplatesIncludesBuildSources(t *testing.T) {
	root := t.TempDir()
	legacy := filepath.Join(root, "scrolls", "game", ".build", "data", "server.cfg.scroll_template")
	if err := os.MkdirAll(filepath.Dir(legacy), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(legacy, []byte("port=1234\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "scroll.yaml.tmpl"), []byte("generated\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	files, err := findLegacyRuntimeTemplates(root)
	if err != nil {
		t.Fatal(err)
	}
	if len(files) != 1 || files[0] != legacy {
		t.Fatalf("legacy templates = %#v, want %q", files, legacy)
	}
}

func TestCatalogPorts(t *testing.T) {
	for _, protocol := range []string{"tcp", "udp", "http", "https"} {
		err := scroll.New().ValidatePort(scroll.Port{Name: "main", Protocol: protocol}).Err()
		if (err == nil) != (protocol == "tcp" || protocol == "udp") {
			t.Fatalf("%s: %v", protocol, err)
		}
	}
}
