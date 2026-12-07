package main

import "testing"

func TestSelectSpecsSupportsCommaSeparatedTargets(t *testing.T) {
	specs, err := selectSpecs("arkserver,rust-oxide")
	if err != nil {
		t.Fatal(err)
	}
	if len(specs) != 2 {
		t.Fatalf("specs = %#v, want two specs", specs)
	}
	if specs[0] != "arkserver" || specs[1] != "rust-oxide" {
		t.Fatalf("targets = %#v, want arkserver and rust-oxide", []string{specs[0], specs[1]})
	}
}

func TestSelectSpecsAllSteamReturnsIndependentTargets(t *testing.T) {
	specs, err := selectSpecs("all-steam")
	if err != nil {
		t.Fatal(err)
	}
	if len(specs) < 10 {
		t.Fatalf("spec count = %d, want all steam targets", len(specs))
	}
	for _, spec := range specs {
		if spec == "all-steam" {
			t.Fatalf("all-steam should resolve to concrete targets: %#v", specs)
		}
		if spec == "dayzserver" {
			t.Fatalf("all-steam should exclude dayzserver: %#v", specs)
		}
	}
}

func TestSelectSpecsRejectsDayZ(t *testing.T) {
	if _, err := selectSpecs("dayzserver"); err == nil {
		t.Fatal("selectSpecs(dayzserver) returned nil error")
	}
}

func TestSelectSpecsDeduplicatesTargetAliases(t *testing.T) {
	targets, err := selectSpecs("cs2,arkserver,cs2server," + prebuiltRef("arkserver"))
	if err != nil || len(targets) != 2 || targets[0] != "cs2server" || targets[1] != "arkserver" {
		t.Fatalf("got %v, %v", targets, err)
	}
}

func TestSelectSpecsRejectsEmptySelection(t *testing.T) {
	if _, err := selectSpecs(", ,"); err == nil {
		t.Fatal("expected an empty target list to fail")
	}
}
