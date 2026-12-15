package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"github.com/highcard-dev/scroll"
)

var envNamePattern = regexp.MustCompile(`^[A-Z][A-Z0-9_]*$`)

func main() {
	legacyTemplates, err := findLegacyRuntimeTemplates(".")
	if err != nil {
		fail(err)
	}
	if len(legacyTemplates) > 0 {
		fail(fmt.Errorf("legacy .scroll_template files are unsupported:\n%s", strings.Join(legacyTemplates, "\n")))
	}
	files, err := findScrollFiles(".")
	if err != nil {
		fail(err)
	}
	if len(files) == 0 {
		fail(errors.New("no scroll.yaml files found"))
	}
	for _, file := range files {
		fmt.Printf("Validating %s\n", filepath.Dir(file))
		if err := validateScroll(file); err != nil {
			fail(fmt.Errorf("%s: %w", file, err))
		}
	}
}

func findLegacyRuntimeTemplates(root string) ([]string, error) {
	var files []string
	err := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			name := d.Name()
			if name == ".git" || name == "node_modules" {
				return filepath.SkipDir
			}
			return nil
		}
		if strings.HasSuffix(d.Name(), ".scroll_template") {
			files = append(files, path)
		}
		return nil
	})
	sort.Strings(files)
	return files, err
}

func findScrollFiles(root string) ([]string, error) {
	var files []string
	err := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			name := d.Name()
			if name == ".git" || name == ".build" || name == "node_modules" {
				return filepath.SkipDir
			}
			return nil
		}
		if d.Name() == "scroll.yaml" {
			files = append(files, path)
		}
		return nil
	})
	sort.Strings(files)
	return files, err
}

func validateScroll(file string) error {
	dir := filepath.Dir(file)
	svc := scroll.New()
	def, err := svc.Load(dir)
	if err != nil {
		return err
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	plan, err := svc.Plan(context.Background(), def, root.FS(), scroll.PlanOptions{Strict: true})
	if err != nil {
		return err
	}
	if err = plan.Diagnostics.Err(); err != nil {
		return err
	}
	for _, warning := range plan.Diagnostics {
		fmt.Fprintf(os.Stderr, "%s: %s (%s)\n", warning.Path, warning.Message, warning.Hint)
	}
	for _, cmd := range def.Commands {
		for _, p := range cmd.Procedures {
			for key, value := range p.Env {
				if !envNamePattern.MatchString(key) {
					return fmt.Errorf("invalid catalog environment name %q", key)
				}
				if strings.HasPrefix(key, "DRUID_PORT_") && strings.HasSuffix(key, "_COLDSTARTER") && value != "generic" && !plan.Includes(value) {
					return fmt.Errorf("coldstarter handler %q is not packaged", value)
				}
			}
		}
	}
	return nil
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "Error:", err)
	os.Exit(1)
}
