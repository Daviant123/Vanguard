package main

import (
	"strings"
	"testing"
)

// App 2.2.0 (addon 1.4.0, Maru-gun audit 3.1 / 3.2): the party board shows why a character is waiting (the
// snapshot's "why", redrawn when it changes) and the Team tab has the in-game macro lines for the selected character.
func TestPageShowsWhyAndMacros(t *testing.T) {
	b, err := webFS.ReadFile("web/index.html")
	if err != nil {
		t.Fatalf("index.html missing: %v", err)
	}
	page := string(b)
	for _, want := range []string{
		"function whyHint(s)", "waiting: ${esc(s.why)}", "${whyHint(s)}", "(chars[n].snapshot || {}).why]",
		"function macroLines(p, name)", "function macroBox(p)", "${macroBox(p)}", "//vg on",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// The Advanced tab's "Timing and extras (1.4.0)" box: every new setting has its menu, fed from config.react.
func TestPageHasMarugunMenus(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{
		"function marugunBox(p)", "${marugunBox(p)}", `"set cast.after "`, `"set cast.after_geo "`, `"set ws.after "`,
		`"set heal.prime_wake "`, `"set geo.enemy_of "`, `"set songs.call "`, "r.cast_after == null",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}
