package main

import (
	"strings"
	"testing"
)

// App 2.3.0 (addon 1.5.0, his request 2026-11-29): menu mirror switch for everyone, the widescan box, where party Geo
// bubbles land, and the Simple / Full view (Simple by default) that hides the rarely used tabs.
func TestPageMirrorScanShiftSimple(t *testing.T) {
	b, err := webFS.ReadFile("web/index.html")
	if err != nil {
		t.Fatalf("index.html missing: %v", err)
	}
	page := string(b)
	for _, want := range []string{
		"function mirrorBox(p)", `"__all mirror on"`, "${mirrorBox(p)}",
		"function scanBox()", "${scanBox()}", "(chars[n].snapshot || {}).scan",
		"function geoShiftBox(p)", "${geoShiftBox(p)}", `"set geo.shift "`, `"set geo.shift_to "`,
		`let viewMode = "simple"`, "function viewTabs(all, p)", "function setView(v)", "viewTabs(allTabs, p)",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.3.1 (addon 1.5.1): the Sortie box has the in-game overlay switch for everyone (config.react.sortie_map).
func TestPageSortieOverlaySwitch(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	for _, want := range []string{"r.sortie_map != null", `"__all sortiemap on"`, `"__all sortiemap off"`} {
		if !strings.Contains(string(b), want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.12.0 (addon 1.15.0, his request 2027-01-01): tick boxes for what followers copy, in Simple view too and per
// character in the Assist box.
func TestPageMirrorKinds(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{
		"Copy the leader's actions", "const MIRROR_KINDS", `["menus", "NPC menus"`, `["warps", "Warps"`, `["trades", "Trades"`,
		`["buys", "Shop buys"`, `["walk", "Walk over to the NPC"`, "function mirrorKinds(r, prefix)", "r.mirror_copy",
		`mirrorKinds(r, "__all ")`, `mirrorKinds(p.config.react, "")`,
	} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
	simple := page[strings.Index(page, `data-view="simple"`):]
	simple = simple[:strings.Index(simple, `data-view="full"`)]
	if !strings.Contains(simple, "${mirrorBox(p)}") {
		t.Errorf("the Copy box is not in Simple view")
	}
}
