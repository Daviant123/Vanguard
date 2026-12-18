package main

import (
	"reflect"
	"testing"
)

func TestSetupCommands(t *testing.T) {
	got := setupCommands([]string{"A", "B", "C"}, "A", "C")
	want := map[string][]string{
		"A": {"leader none", "autosetup", "party"},
		"B": {"leader A", "autosetup", "follow on", "assist on"},
		"C": {"leader A", "autosetup", "role healer", "follow on", "assist on"},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("setup commands:\n got  %v\n want %v", got, want)
	}
	// no healer picked, one character alone: no invites, no role change
	got = setupCommands([]string{"A"}, "A", "")
	if !reflect.DeepEqual(got, map[string][]string{"A": {"leader none", "autosetup"}}) {
		t.Fatalf("solo: %v", got)
	}
	// the leader can be the healer when nobody else can heal
	got = setupCommands([]string{"A", "B"}, "A", "A")
	if !reflect.DeepEqual(got["A"], []string{"leader none", "autosetup", "role healer", "party"}) {
		t.Fatalf("leader healer: %v", got["A"])
	}
}
