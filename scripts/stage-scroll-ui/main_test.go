package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/highcard-dev/scroll"
	"gopkg.in/yaml.v3"
)

func TestStageAuthoredPreservesReleaseFilesWithoutCaches(t *testing.T) {
	root := t.TempDir()
	source, destination := filepath.Join(root, "source"), filepath.Join(root, "release")
	files := map[string][]byte{
		"scroll.yaml":                        []byte("# Preserve authored configuration exactly\nui: {}\n"),
		".meta/en-US.md":                     []byte("SpaceDruids"),
		"private/client/Cargo.toml":          []byte("[package]\nname='game'\n"),
		"private/client/Cargo.lock":          []byte("version = 4\n"),
		"private/client/src/lib.rs":          []byte("fn main() {}"),
		"private/client/build.sh":            []byte("#!/bin/sh\n"),
		"private/client/wit/browser.wit":     []byte("package example:browser;"),
		"private/client/audio/bank.pcm":      {0, 1, 255, 3},
		"private/dist/app.wasm":              {0, 97, 115, 109},
		"public/dist/app.wasm":               {0, 97, 115, 109, 1},
		"data/server.ts":                     []byte("export {}"),
		"data/assets/immutable-original.tar": {1, 2, 3},
		"data/assets/retained.json":          []byte("[]"),
	}
	for path, content := range files {
		path = filepath.Join(source, path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, content, 0755); err != nil {
			t.Fatal(err)
		}
	}
	caches := []string{"private/client/.DS_Store"}
	if err := os.WriteFile(filepath.Join(source, caches[0]), []byte("Finder"), 0644); err != nil {
		t.Fatal(err)
	}
	for _, scope := range []string{"", "private/client", "public/project", "data/nested"} {
		for _, cache := range []string{"target", ".git", "node_modules", "__pycache__"} {
			path := filepath.Join(scope, cache, "nested", "cache.bin")
			caches = append(caches, path)
			fullPath := filepath.Join(source, path)
			if err := os.MkdirAll(filepath.Dir(fullPath), 0755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(fullPath, []byte("local cache"), 0644); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := stageAuthored(source, destination); err != nil {
		t.Fatal(err)
	}
	for path, want := range files {
		got, err := os.ReadFile(filepath.Join(destination, path))
		if err != nil || !bytes.Equal(got, want) {
			t.Errorf("release file %s changed: %v", path, err)
		}
	}
	for _, path := range caches {
		if _, err := os.Stat(filepath.Join(destination, path)); !os.IsNotExist(err) {
			t.Errorf("cache %s entered release: %v", path, err)
		}
		if _, err := os.Stat(filepath.Join(source, path)); err != nil {
			t.Errorf("local cache %s must remain untouched: %v", path, err)
		}
	}
	info, err := os.Stat(filepath.Join(destination, "private/client/build.sh"))
	if err != nil || info.Mode().Perm()&0111 == 0 {
		t.Fatalf("build script executable mode lost: %v", err)
	}
}

func TestStageAddsPrivateUIAndMinecraftManifest(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "scrolls", "minecraft", "papermc", "1.21.7")
	if err := os.MkdirAll(source, 0755); err != nil {
		t.Fatal(err)
	}
	metadata := filepath.Join(filepath.Dir(source), ".meta")
	if err := os.MkdirAll(metadata, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(metadata, "en-US.md"), []byte("---\nname: Paper\n---\nPresentation\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "scroll.yaml"), []byte("name: test\ndesc: test\nversion: 0.0.1\napp_version: 1.21.7\ncommands: {}\nvolumes: {data: {size: 1Gi}}\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(source, "data", "data", "data"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "data", "data", "data", "server.properties.default"), []byte("max-players=20\n"), 0644); err != nil {
		t.Fatal(err)
	}
	uiSource, bundle := writeTestUISource(t)
	for _, name := range []string{"guest/src/lib.rs", "guest/Cargo.toml", "guest/Cargo.lock", "build.sh", "wit/client.wit", "guest/target/build/cache"} {
		file := filepath.Join(uiSource, name)
		if err := os.MkdirAll(filepath.Dir(file), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, []byte("fixture"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	for _, dir := range []string{source, metadata, filepath.Join(uiSource, "wit")} {
		if err := os.WriteFile(filepath.Join(dir, ".DS_Store"), []byte("Finder"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(uiSource, "dist", "stale.js"), []byte("stale\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(uiSource, "node_modules", "dependency"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(uiSource, "node_modules", "dependency", "index.js"), []byte("dependency\n"), 0644); err != nil {
		t.Fatal(err)
	}
	destination := filepath.Join(root, "staged")

	if err := stage(source, destination, bundle); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(destination, ".meta", "en-US.md")); err != nil {
		t.Fatal("family presentation missing from release", err)
	}

	for _, dir := range []string{"", ".meta", "private/wit", "public/wit"} {
		if _, err := os.Stat(filepath.Join(destination, dir, ".DS_Store")); !os.IsNotExist(err) {
			t.Fatalf("Finder metadata in staged %q: %v", dir, err)
		}
	}

	stagedYAML, err := os.ReadFile(filepath.Join(destination, "scroll.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	if string(stagedYAML) == "" || !contains(string(stagedYAML), "wasm: private/dist/app.wasm") {
		t.Fatalf("staged yaml = %s", stagedYAML)
	}
	if !strings.Contains(string(stagedYAML), "public/dist/app.wasm") {
		t.Fatal("Minecraft release is missing its default public declaration")
	}
	for _, name := range []string{"dist/app.wasm", "guest/Cargo.toml", "build.sh", "wit/client.wit"} {
		if _, err := os.Stat(filepath.Join(destination, "data", "data", "public", name)); err != nil {
			t.Fatal("default public project is incomplete", err)
		}
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", "public")); !os.IsNotExist(err) {
		t.Fatal("public project was duplicated inside the private project")
	}
	var stagedScroll map[string]any
	if err := yaml.Unmarshal(stagedYAML, &stagedScroll); err != nil {
		t.Fatal(err)
	}
	ui := stagedScroll["ui"].(map[string]any)
	commands := stagedScroll["commands"].(map[string]any)
	if ui["wasm"] != "private/dist/app.wasm" || ui["buildcommand"] != "build_ui_private" {
		t.Fatalf("invalid UI: %#v", ui)
	}
	for _, scope := range []string{"private", "public"} {
		command := commands["build_ui_"+scope].(map[string]any)
		procedure := command["procedures"].([]any)[0].(map[string]any)
		if procedure["image"] != "rust:1.99-slim-bookworm" || !strings.Contains(fmt.Sprint(procedure["command"]), "sh ./build.sh") {
			t.Fatalf("Rust build recipe missing: %#v", procedure)
		}
	}
	if chunks, exists := stagedScroll["volumes"].(map[string]any)["data"].(map[string]any)["chunks"]; exists {
		t.Fatalf("automatic data chunking was replaced by explicit chunks: %#v", chunks)
	}
	manifestBytes, err := os.ReadFile(filepath.Join(destination, "data", "data", "data", ".druid", "config-editor.manifest.json"))
	if err != nil {
		t.Fatal(err)
	}
	var got manifest
	if err := json.Unmarshal(manifestBytes, &got); err != nil {
		t.Fatal(err)
	}
	if got.Server.Family != "minecraft" || got.Server.AppVersion != "1.21.7" {
		t.Fatalf("manifest server = %#v", got.Server)
	}
	if len(got.Files) != 1 || len(got.Files[0].Sections) < 4 {
		t.Fatalf("manifest files = %#v", got.Files)
	}
	if got.Files[0].Path != "server.properties" {
		t.Fatalf("runtime-relative manifest path = %q, want server.properties", got.Files[0].Path)
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", "dist", "app.wasm")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", "src", "app.ts")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", "package.json")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", "dist", "stale.js")); !os.IsNotExist(err) {
		t.Fatalf("stale build output was packaged: %v", err)
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", "node_modules")); !os.IsNotExist(err) {
		t.Fatalf("node_modules was packaged: %v", err)
	}
	for _, name := range []string{"guest/src/lib.rs", "guest/Cargo.toml", "guest/Cargo.lock", "build.sh", "wit/client.wit"} {
		if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", name)); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", "guest", "target")); !os.IsNotExist(err) {
		t.Fatalf("Rust build output was packaged: %v", err)
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "data", "server.properties")); !os.IsNotExist(err) {
		t.Fatalf("active config was unexpectedly created beside packaged default: %v", err)
	}
}

func TestStagePreservesDeclaredPublicUI(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "scrolls", "minecraft", "vanilla", "1.20.4")
	if err := os.MkdirAll(filepath.Join(source, "data", "data", "public", "custom"), 0755); err != nil {
		t.Fatal(err)
	}
	content := "name: fixture\ndesc: fixture\nversion: 1.0.0\napp_version: 1.20.4\ncommands: {}\nvolumes: {data: {size: 1Gi, chunks: [{name: data, path: data}]}}\nui:\n  volume: data\n  assets: [public/custom/view.wasm]\n"
	if err := os.WriteFile(filepath.Join(source, "scroll.yaml"), []byte(content), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "data", "data", "public", "custom", "view.wasm"), []byte("public fixture"), 0644); err != nil {
		t.Fatal(err)
	}
	_, bundle := writeTestUISource(t)
	destination := filepath.Join(root, "staged")
	if err := stage(source, destination, bundle); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(destination, "scroll.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(data), "public/custom/view.wasm") || !strings.Contains(string(data), "public-ui") {
		t.Fatal("public declaration/chunk lost")
	}
	artifact, err := os.ReadFile(filepath.Join(destination, "data", "data", "public", "custom", "view.wasm"))
	if err != nil || string(artifact) != "public fixture" {
		t.Fatalf("custom public artifact changed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "public", "dist", "app.wasm")); !os.IsNotExist(err) {
		t.Fatal("custom public UI was supplemented with the default")
	}
}

func TestStageRequiresDefaultPublicArtifact(t *testing.T) {
	uiSource, bundle := writeTestUISource(t)
	if err := os.Remove(filepath.Join(uiSource, "public", "dist", "app.wasm")); err != nil {
		t.Fatal(err)
	}
	source := filepath.Join(t.TempDir(), "minecraft", "fixture")
	if err := os.MkdirAll(source, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "scroll.yaml"), []byte("name: fixture\ncommands: {}\nvolumes: {data: {size: 1Gi}}\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := stage(source, filepath.Join(t.TempDir(), "staged"), bundle); err == nil {
		t.Fatal("staged an incomplete default public UI")
	}
}

func TestStageRustProjectWithoutNpm(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "scrolls", "minecraft", "minecraft-vanilla", "1.20.4")
	if err := os.MkdirAll(source, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "scroll.yaml"), []byte("name: test\ndesc: test\nversion: 0.0.1\napp_version: 1.20.4\ncommands: {}\nvolumes: {data: {size: 1Gi}}\n"), 0644); err != nil {
		t.Fatal(err)
	}
	uiSource, bundle := writeTestUISource(t)
	if err := os.Remove(filepath.Join(uiSource, "package.json")); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"build.sh", "guest/Cargo.toml", "guest/Cargo.lock", "wit/client.wit"} {
		path := filepath.Join(uiSource, name)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("fixture"), 0755); err != nil {
			t.Fatal(err)
		}
	}
	destination := filepath.Join(root, "staged")
	if err := stage(source, destination, bundle); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"build.sh", "guest/Cargo.toml", "guest/Cargo.lock", "wit/client.wit", "dist/app.wasm"} {
		if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", name)); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := os.Stat(filepath.Join(destination, "data", "data", "private", "package.json")); !os.IsNotExist(err) {
		t.Fatal("Rust staging must not require or synthesize an npm manifest", err)
	}
}

func TestStageAppendsPrivateDataChunkToExistingExplicitChunks(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "scrolls", "lgsm", "pzserver")
	if err := os.MkdirAll(filepath.Join(source, "data", "data", "data", "lgsm"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "scroll.yaml"), []byte("name: test\ndesc: test\nversion: 0.0.1\ncommands: {}\nvolumes: {data: {size: 1Gi, chunks: [{name: lgsm, path: lgsm}]}}\n"), 0644); err != nil {
		t.Fatal(err)
	}
	_, bundle := writeTestUISource(t)
	destination := filepath.Join(root, "staged")
	if err := stage(source, destination, bundle); err != nil {
		t.Fatal(err)
	}
	stagedYAML, err := os.ReadFile(filepath.Join(destination, "scroll.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	var stagedScroll map[string]any
	if err := yaml.Unmarshal(stagedYAML, &stagedScroll); err != nil {
		t.Fatal(err)
	}
	chunks, ok := stagedScroll["volumes"].(map[string]any)["data"].(map[string]any)["chunks"].([]any)
	if !ok {
		t.Fatalf("staged chunks = %#v", stagedScroll["volumes"].(map[string]any)["data"].(map[string]any)["chunks"])
	}
	wantPaths := map[string]bool{"lgsm": false, "Zomboid": false, "private": false}
	for _, value := range chunks {
		chunk, ok := value.(map[string]any)
		if ok {
			if path, wanted := chunk["path"].(string); wanted {
				if _, exists := wantPaths[path]; exists {
					wantPaths[path] = true
				}
			}
		}
	}
	for path, found := range wantPaths {
		if !found {
			t.Fatalf("explicit data chunk %q missing from %#v", path, chunks)
		}
	}
}

func TestCatalogCoversEveryReleasedFamily(t *testing.T) {
	sources := []string{
		"scrolls/minecraft/papermc/1.21.7", "scrolls/minecraft/minecraft-vanilla/1.21.7",
		"scrolls/minecraft/minecraft-spigot/1.21.8", "scrolls/minecraft/forge/1.21.7",
		"scrolls/minecraft/cuberite/latest", "scrolls/rust/rust-vanilla/latest", "scrolls/rust/rust-oxide/latest",
		"scrolls/hytale/hytale-standalone", "scrolls/hytale/hytale-druid-gg",
		"scrolls/lgsm/arkserver", "scrolls/lgsm/cs2server", "scrolls/lgsm/csgoserver", "scrolls/lgsm/dayzserver",
		"scrolls/lgsm/gmodserver", "scrolls/lgsm/pwserver", "scrolls/lgsm/pzserver", "scrolls/lgsm/sdtdserver", "scrolls/lgsm/untserver",
	}
	for _, source := range sources {
		if _, err := familyManifest(source, "latest"); err != nil {
			t.Errorf("%s: %v", source, err)
		}
	}
}

func TestLinuxGSMCatalogsExposeManagementAndGameConfiguration(t *testing.T) {
	want := map[string][]string{
		"arkserver":  {"lgsm/config-lgsm/arkserver/arkserver.cfg", "serverfiles/ShooterGame/Saved/Config/LinuxServer/GameUserSettings.ini", "serverfiles/ShooterGame/Saved/Config/LinuxServer/Game.ini"},
		"cs2server":  {"lgsm/config-lgsm/cs2server/cs2server.cfg", "serverfiles/game/csgo/cfg/server.cfg"},
		"csgoserver": {"lgsm/config-lgsm/csgoserver/csgoserver.cfg", "serverfiles/csgo/cfg/csgoserver.cfg"},
		"dayzserver": {"lgsm/config-lgsm/dayzserver/common.cfg", "lgsm/config-lgsm/dayzserver/dayzserver.cfg", "serverfiles/cfg/dayzserver.server.cfg"},
		"gmodserver": {"lgsm/config-lgsm/gmodserver/gmodserver.cfg", "serverfiles/garrysmod/cfg/gmodserver.cfg"},
		"pwserver":   {"lgsm/config-lgsm/pwserver/common.cfg", "lgsm/config-lgsm/pwserver/pwserver.cfg", "serverfiles/Pal/Saved/Config/LinuxServer/PalWorldSettings.ini"},
		"pzserver":   {"lgsm/config-lgsm/pzserver/pzserver.cfg", "Zomboid/Server/pzserver.ini"},
		"sdtdserver": {"lgsm/config-lgsm/sdtdserver/sdtdserver.cfg", "serverfiles/sdtdserver.xml"},
		"untserver":  {"lgsm/config-lgsm/untserver/untserver.cfg", "serverfiles/Servers/untserver/Config.json", "serverfiles/Servers/untserver/Commands.dat", "serverfiles/Servers/untserver/WorkshopDownloadConfig.json"},
	}
	for id, paths := range want {
		got, err := familyManifest("scrolls/lgsm/"+id, "latest")
		if err != nil {
			t.Fatalf("%s: %v", id, err)
		}
		gotPaths := make([]string, 0, len(got.Files))
		for _, file := range got.Files {
			gotPaths = append(gotPaths, file.Path)
		}
		if strings.Join(gotPaths, "\n") != strings.Join(paths, "\n") {
			t.Errorf("%s paths = %#v, want %#v", id, gotPaths, paths)
		}
	}
}

func TestHytaleCatalogIncludesEveryDocumentedTopLevelConfiguration(t *testing.T) {
	got, err := familyManifest("scrolls/hytale/hytale-standalone", "latest")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"Server/config.json", "Server/permissions.json", "Server/whitelist.json", "Server/bans.json"}
	gotPaths := make([]string, 0, len(got.Files))
	for _, file := range got.Files {
		gotPaths = append(gotPaths, file.Path)
	}
	if strings.Join(gotPaths, "\n") != strings.Join(want, "\n") {
		t.Fatalf("Hytale paths = %#v, want %#v", gotPaths, want)
	}
}

func TestSevenDaysToDieUsesTypedXMLProperties(t *testing.T) {
	got, err := familyManifest("scrolls/lgsm/sdtdserver", "latest")
	if err != nil {
		t.Fatal(err)
	}
	if got.Files[1].Format != "xml-properties" {
		t.Fatalf("7 Days to Die game config format = %q", got.Files[1].Format)
	}
}

func TestCuberiteCatalogIncludesDocumentedServerAndDefaultWorldConfiguration(t *testing.T) {
	got, err := familyManifest("scrolls/minecraft/cuberite/latest", "latest")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"settings.ini", "webadmin.ini",
		"world/world.ini", "world_nether/world.ini", "world_the_end/world.ini",
		"monsters.ini", "motd.txt", "crafting.txt", "brewing.txt",
		"furnace.txt", "items.ini",
	}
	gotPaths := make([]string, 0, len(got.Files))
	for _, file := range got.Files {
		gotPaths = append(gotPaths, file.Path)
	}
	if strings.Join(gotPaths, "\n") != strings.Join(want, "\n") {
		t.Fatalf("Cuberite paths = %#v, want %#v", gotPaths, want)
	}
}

func TestArkCatalogIncludesTypedSettingsAndRawFallback(t *testing.T) {
	got, err := familyManifest("scrolls/lgsm/arkserver", "arkserver")
	if err != nil {
		t.Fatal(err)
	}
	if got.Server.Family != "ark" || len(got.Files) != 3 {
		t.Fatalf("ARK manifest = %#v", got)
	}
	if len(got.Files[1].Sections) < 3 || len(got.Files[2].Sections[0].Fields) < 10 {
		t.Fatalf("ARK typed coverage is incomplete: %#v", got.Files)
	}
}

func TestEnsureConfigFilesCreatesRuntimeDefaultsButPreservesTemplates(t *testing.T) {
	root := t.TempDir()
	template := filepath.Join(root, "data", "templated.cfg.scroll_template")
	if err := os.MkdirAll(filepath.Dir(template), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(template, []byte("generated=true\n"), 0644); err != nil {
		t.Fatal(err)
	}
	packagedDefault := filepath.Join(root, "data", "packaged.cfg.default")
	if err := os.WriteFile(packagedDefault, []byte("generated=false\n"), 0644); err != nil {
		t.Fatal(err)
	}
	config := manifest{Files: []fileSchema{
		{Path: "templated.cfg", Format: "key-value"},
		{Path: "packaged.cfg", Format: "key-value"},
		{Path: "generated.cfg", Format: "key-value"},
		{Path: "config.json", Format: "json", CreateIfMissing: true},
		{Path: "server/druid/cfg/server.cfg", Format: "key-value", CreateIfMissing: true},
		{Path: "settings.ini", Format: "ini", CreateIfMissing: true},
	}}

	if err := ensureConfigFiles(root, config); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, "data", "templated.cfg")); !os.IsNotExist(err) {
		t.Fatalf("template output was unexpectedly created: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, "data", "packaged.cfg")); !os.IsNotExist(err) {
		t.Fatalf("packaged-default output was unexpectedly created: %v", err)
	}
	generatedDefault, err := os.ReadFile(filepath.Join(root, "data", "generated.cfg.default"))
	if err != nil || len(generatedDefault) == 0 {
		t.Fatalf("generated fallback must be non-empty so OCI packaging retains it: %q, %v", generatedDefault, err)
	}
	jsonBytes, err := os.ReadFile(filepath.Join(root, "data", "config.json"))
	if err != nil || string(jsonBytes) != "{}\n" {
		t.Fatalf("JSON default = %q, %v", jsonBytes, err)
	}
	rustBytes, err := os.ReadFile(filepath.Join(root, "data", "server", "druid", "cfg", "server.cfg"))
	if err != nil || !strings.Contains(string(rustBytes), "server.maxplayers 75") ||
		!strings.Contains(string(rustBytes), "server.level Procedural Map") ||
		!strings.Contains(string(rustBytes), "server.headerimage https://druid.gg/") ||
		!strings.Contains(string(rustBytes), "server.url https://druid.gg/") {
		t.Fatalf("Rust default = %q, %v", rustBytes, err)
	}
	cuberiteBytes, err := os.ReadFile(filepath.Join(root, "data", "settings.ini"))
	if err != nil || !strings.Contains(string(cuberiteBytes), "[Server]") ||
		!strings.Contains(string(cuberiteBytes), "Ports=25565") ||
		!strings.Contains(string(cuberiteBytes), "[Worlds]") {
		t.Fatalf("Cuberite default = %q, %v", cuberiteBytes, err)
	}
}

func TestRustStartScriptsDoNotOverrideUIManagedConvars(t *testing.T) {
	managed := []string{
		"-server.maxplayers", "-server.hostname", "-server.level", "-server.worldsize",
		"-server.saveinterval", "-server.globalchat", "-server.description",
		"-server.headerimage", "-server.url",
	}
	for _, variant := range []string{"rust-vanilla", "rust-oxide"} {
		path := filepath.Join("..", "..", "scrolls", "rust", variant, "latest", "data", "data", "data", "start.sh")
		contents, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		for _, flag := range managed {
			if strings.Contains(string(contents), flag) {
				t.Errorf("%s still overrides UI-managed convar %s", variant, flag)
			}
		}
		if !strings.Contains(string(contents), `-server.identity "druid"`) {
			t.Errorf("%s must retain server.identity to locate data/server/druid/cfg/server.cfg", variant)
		}
	}
}

// Scrolls with their own UI do not receive the generated game-server editor.
func usesGeneratedGameServerUI(path string) bool {
	path = filepath.ToSlash(path)
	return !strings.Contains(path, "/.sample/") &&
		!strings.Contains(path, "/spacedruids") &&
		!strings.Contains(path, "/gunter3/") &&
		!strings.Contains(path, "/asset-library/") && !strings.Contains(path, "/hermes/") && !strings.Contains(path, "/cliproxyapi/") && !strings.Contains(path, "/mcp-starter/")
}

func TestCatalogCoversEveryCheckedInGameServerScroll(t *testing.T) {
	count := 0
	err := filepath.Walk(filepath.Join("..", "..", "scrolls"), func(path string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		if info.IsDir() || info.Name() != "scroll.yaml" || !usesGeneratedGameServerUI(path) {
			return nil
		}
		count++
		if _, err := familyManifest(filepath.ToSlash(path), "test"); err != nil {
			t.Errorf("%s: %v", path, err)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if count != 128 {
		t.Fatalf("checked Scroll count = %d, want 128", count)
	}
}

func TestEveryCheckedInGameServerScrollStagesAsACompleteUIPackage(t *testing.T) {
	_, bundle := writeTestUISource(t)
	count := 0
	err := filepath.Walk(filepath.Join("..", "..", "scrolls"), func(path string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		if info.IsDir() || info.Name() != "scroll.yaml" || !usesGeneratedGameServerUI(path) {
			return nil
		}
		count++
		destination := filepath.Join(t.TempDir(), "artifact")
		if err := stage(filepath.Dir(path), destination, bundle); err != nil {
			t.Errorf("stage %s: %v", path, err)
			return nil
		}
		svc := scroll.New()
		def, err := svc.Load(destination)
		if err != nil {
			return err
		}
		plan, err := svc.Plan(t.Context(), def, os.DirFS(destination), scroll.PlanOptions{Strict: true})
		if err != nil {
			return err
		}
		if err = plan.Diagnostics.Err(); err != nil {
			return fmt.Errorf("%s: %w", path, err)
		}
		for _, asset := range append([]string{def.UI.WASM}, def.UI.Assets...) {
			if !plan.Includes("data/" + def.UI.Volume + "/" + asset) {
				t.Errorf("%s missing packaged UI %s", path, asset)
			}
		}
		publicWASM := filepath.Join(destination, "data", "data", "public", "dist", "app.wasm")
		_, publicErr := os.Stat(publicWASM)
		minecraft := strings.Contains(filepath.ToSlash(path), "/minecraft/")
		if minecraft && publicErr != nil {
			t.Errorf("%s is missing its default public UI: %v", path, publicErr)
		}
		if !minecraft && !os.IsNotExist(publicErr) {
			t.Errorf("%s unexpectedly received a Minecraft public UI", path)
		}
		manifestBytes, err := os.ReadFile(filepath.Join(destination, "data", "data", "data", ".druid", "config-editor.manifest.json"))
		if err != nil {
			t.Errorf("manifest %s: %v", path, err)
			return nil
		}
		var got manifest
		if err := json.Unmarshal(manifestBytes, &got); err != nil {
			t.Errorf("parse manifest %s: %v", path, err)
			return nil
		}
		expected, manifestErr := familyManifest(filepath.ToSlash(path), "test")
		if manifestErr != nil {
			t.Errorf("catalog %s: %v", path, manifestErr)
			return nil
		}
		for index, file := range got.Files {
			if strings.HasPrefix(file.Path, "data/") {
				t.Errorf("%s exposes artifact path %q instead of a runtime-relative path", path, file.Path)
			}
			target := filepath.Join(destination, "data", "data", "data", filepath.FromSlash(file.Path))
			if _, err := os.Stat(target); err != nil {
				_, templateErr := os.Stat(target + ".scroll_template")
				_, defaultErr := os.Stat(target + ".default")
				if templateErr != nil && defaultErr != nil && expected.Files[index].CreateIfMissing {
					t.Errorf("%s has neither config nor template for %s", path, file.Path)
				}
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if count != 128 {
		t.Fatalf("staged Scroll count = %d, want 128", count)
	}
}

func writeTestUISource(t *testing.T) (string, string) {
	t.Helper()
	uiSource := filepath.Join(t.TempDir(), "ui")
	if err := os.MkdirAll(filepath.Join(uiSource, "src"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(uiSource, "package.json"), []byte("{}\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(uiSource, "src", "app.ts"), []byte("export const source = true;\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(uiSource, "dist"), 0755); err != nil {
		t.Fatal(err)
	}
	bundle := filepath.Join(uiSource, "dist", "app.wasm")
	if err := os.WriteFile(bundle, []byte("wasm"), 0644); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"build.sh", "wit/client.wit", "public/dist/app.wasm", "public/guest/Cargo.toml"} {
		file := filepath.Join(uiSource, name)
		if err := os.MkdirAll(filepath.Dir(file), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, []byte("public fixture"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	return uiSource, bundle
}

func contains(value, part string) bool {
	for i := 0; i+len(part) <= len(value); i++ {
		if value[i:i+len(part)] == part {
			return true
		}
	}
	return false
}
