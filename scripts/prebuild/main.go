package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"strings"
)

var steamTargets = []string{
	"arkserver", "cs2server", "csgoserver", "gmodserver", "pwserver",
	"pzserver", "rust-oxide", "rust-vanilla", "sdtdserver", "untserver",
}

func prebuiltRef(target string) string {
	repository, tag := "scroll-lgsm", target
	if strings.HasPrefix(target, "rust-") {
		repository, tag = "scroll-"+target, "latest"
	}
	return "artifacts.druid.gg/druid-team/" + repository + ":" + tag + "-prebuild"
}

func selectSpecs(raw string) ([]string, error) {
	if raw == "" || raw == "all-steam" {
		return steamTargets, nil
	}
	var selected []string
	seen := make(map[string]bool)
	for _, token := range strings.Split(raw, ",") {
		name := strings.TrimSpace(token)
		if name == "" {
			continue
		}
		found := false
		for _, target := range steamTargets {
			if name == target || name == strings.TrimSuffix(target, "server") || name == prebuiltRef(target) {
				if !seen[target] {
					selected = append(selected, target)
					seen[target] = true
				}
				found = true
				break
			}
		}
		if !found {
			return nil, fmt.Errorf("unknown prebuild target %q", name)
		}
	}
	if len(selected) == 0 {
		return nil, fmt.Errorf("expected a Steam prebuild target")
	}
	return selected, nil
}

func run() error {
	raw := flag.String("targets", "all-steam", "one target, comma-separated targets, or all-steam")
	list := flag.Bool("list-targets", false, "print selected targets as JSON")
	flag.Parse()
	targets, err := selectSpecs(*raw)
	if err != nil {
		return err
	}
	if *list {
		return json.NewEncoder(os.Stdout).Encode(targets)
	}
	for _, target := range targets {
		cmd := exec.Command("bash", "scripts/prebuild/prebuild.sh", target)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("prebuild %s: %w", target, err)
		}
	}
	return nil
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
