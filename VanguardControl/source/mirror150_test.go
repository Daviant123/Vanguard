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

// App 2.13.0 (addon 1.16.0): the Geomancer box's "Cure whoever most of them attack" switch (extra.cure_spread).
func TestPageGeoCureSpread(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{"x.cure_spread !== undefined", `set("geo.cure_spread", "true")`, "Several mobs: Cure whoever most of them attack"} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.13.0 (addon 1.18.0): the Geomancer box's "Move the Geo bubble" switch (extra.geo_move).
func TestPageGeoMove(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{"x.geo_move !== undefined", `set("geo.move", "true")`, `set("geo.move", "false")`, "Move the Geo bubble when the mob walks out of it or the camp moves"} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.13.0 (addon 1.18.2): the Geomancy tab's "Moving the luopan" box - wait before moving, keep a boosted luopan.
func TestPageGeoMoveBox(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{"function geoMoveBox(p)", "${geoMoveBox(p)}", "r.geo_move_delay == null", `sel("set geo.move_delay "`,
		`"set geo.keep_boosted true"`, `sel("set geo.new_delay "`, "Wait before a new luopan", `"set geo.keep_boosted false"`, "Keep the luopan while Bolster is up or when it was put down with Blaze of Glory"} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.13.0 (addon 1.19.0): the Danger awareness box's "also out of round areas that only do damage" switch.
func TestPageDodgeDamage(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{"r.danger_dodge_damage != null", `"__all set danger.dodge_damage true"`, "also out of round areas that only do damage"} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.13.0 (addon 1.19.5): the Geomancy tab's "Putting the luopan down" box, and "Moving the luopan" reading the
// settings from "extra" (where the addon sends them: reading "react" hid the box from 1.18.2 to 1.19.4).
func TestPageGeoPlaceBox(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{"function geoPlaceBox(p)", "${geoPlaceBox(p)}", `sel("set geo.place_when "`, `sel("set geo.place_wait "`,
		`"set geo.party_fight true"`, "once the mob stops moving (default)", "Putting the luopan down"} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
	i := strings.Index(page, "function geoMoveBox(p)")
	if i < 0 || !strings.Contains(page[i:i+400], "const r = (p.config || {}).extra;") {
		t.Errorf("Moving the luopan must read the settings from config.extra")
	}
}

// App 2.13.0 (addon 1.19.6): Save all on the Profile bar; the Crowd control box's spell list (the charm box's).
func TestPageSaveAllAndCrowdList(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{`onclick="profSaveAll()"`, `profDo("do=saveall")`, `sleepList(c, "sleep", "the mob"`, `sleepList(c, "charmsleep", "the charmed member"`, "const c = (p.config || {}).crowd;"} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.13.0 (addon 1.19.5): the Crowd control box lives on the Enfeebles tab (moved from the Combat tab).
func TestPageCrowdBox(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	i := strings.Index(page, "function debuffsTab(p)")
	if i < 0 || !strings.Contains(page[i:i+2000], "${crowdBox(p)}") {
		t.Errorf("the Enfeebles tab has no Crowd control box")
	}
	if strings.Count(page, "<h3>Crowd control</h3>") != 1 {
		t.Errorf("the Crowd control box should be in one place only")
	}
}

// App 2.13.0 (addon 1.19.4): the Team tab's "Game chat" box (how many Vanguard lines reach the game chat).
func TestPageChatLevel(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{"x.chat == null", `sel("__all chat "`, `{v: "quiet", l: "Quiet (problems only)"}`, "Vanguard lines in the game chat (everyone)"} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.13.0: the settings search box at the top.
func TestPageSettingsSearch(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{`id="search"`, `id="searchres"`, "function runSearch()", "function searchItems(root)", "function searchGo(n)",
		"function tabHtmlFor(id, c, p, s)", "const REASON_TAB", "What ${esc(selected)} did lately"} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
}

// App 2.13.0 fix (his report 2027-01-02: a search click "doesnt take me directily to it"): the outline survives the
// tab's redraws, activity lines point at the setting (a reason with brackets inside, or none), look-alike drop-downs
// (the Pianissimo rows) are told apart, and the results list stays on screen.
func TestPageSearchGoesToSetting(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{
		"function searchRefocus(scroll)", "if (searchFocus) searchRefocus(false);", // re-outlined after each redraw
		"clearTimeout(searchFocusTimer)",                                         // an earlier click's timer
		"function lastBrackets(t)", "why = lc(lastBrackets(txt))",                // "(song (for Daviant))"
		"searchHits.push({tab: have.id, key})", "the Team tab's party board last", // activity lines -> the setting
		`it.uid = it.key + "#" + count[it.key]`, "x.uid === f.key",               // which one of alike items
		`box.style.left = "0"; box.style.right = "auto"`,                         // the list on screen
	} {
		if !strings.Contains(page, want) {
			t.Errorf("the page has no %q", want)
		}
	}
	if strings.Contains(page, `behavior: "smooth"`) {
		t.Errorf("a smooth scroll is cut short by the next redraw")
	}
}

// App 2.13.0 (addon 1.16.1): the Copy box's "Unlock stuck characters" button.
func TestPageMirrorUnlock(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	if !strings.Contains(string(b), `post('*','mirror unlock')`) {
		t.Errorf("the page has no Unlock button")
	}
}

// Addon 1.16.4: the Copy box's "Hide the copied menu" switch.
func TestPageMirrorHide(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	if !strings.Contains(string(b), `"__all mirror hide on"`) {
		t.Errorf("the page has no Hide the copied menu switch")
	}
}
