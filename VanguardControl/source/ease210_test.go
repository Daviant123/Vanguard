package main

import (
	"strings"
	"testing"
)

// Phase 2 item 2.10 (ease of use): the Team tab's Simple view (Basics box, Party and Movement first), the first-run
// wizard (the line to type; a button that asks a connected character to load Vanguard on the others through
// /api/send) and the remembered view. The page's behaviour is tested in addons/Vanguard/tests/test_ease_210.py.
func TestPageEaseOfUse210(t *testing.T) {
	b, err := webFS.ReadFile("web/index.html")
	if err != nil {
		t.Fatalf("index.html missing: %v", err)
	}
	page := string(b)
	for _, want := range []string{
		`<div id="wizard"></div>`, "function renderWizard()", `var LOAD_LINE = "//lua load vanguard"`,
		"function loadOthers()", `post(from, "loadothers")`, "function basicsBox(c, p)", "${basicsBox(c, p)}",
		`if (viewMode === "simple") return`, `localStorage.setItem("vg.view", v)`, "function setLeader(n)",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
	// Party and Movement before the other Team boxes in Full view
	full := page[strings.Index(page, `data-view="full"`):]
	if p, s := strings.Index(full, "${partyMove}"), strings.Index(full, "${timerBox()}"); p < 0 || s < 0 || p > s {
		t.Errorf("Full view: Party and Movement should come before the other Team boxes")
	}
}
