package main

import (
	"strings"
	"testing"
)

// App 2.8.0 (addon 1.11.0): the Healing tab's Party 1 / 2 / 3 grid (his ask 2026-12-28: CurePlease's look for alliance
// curing), its HP bars updated in place, and the Team tab's "did:" line.
func TestPageAllianceGridAndDoing(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{
		"function allyGrid(p, s)", "${allyGrid(p, s)}", "function allyBars(s)", "heal:() => healTab(p, s)",
		`if (tab === "heal") allyBars(s)`, "menu heal ${esc(n)} on", "menu priority ${esc(n)}",
		"function doingHint(s)", "${doingHint(s)}", "(chars[n].snapshot || {}).did",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}
