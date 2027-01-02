// Profiles, CurePlease-style (user request 2026-10-15): a character's whole setup for a job - role, weapon skill,
// abilities with their thresholds, cure tiers, buffs, songs, geo, enfeebles, modules and the other settings - is
// saved by the app as a file in "profiles" next to the exe, and can be loaded onto any character. A profile can
// be set to load by itself whenever a character is on that job.
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

var profileName = regexp.MustCompile(`^[A-Za-z0-9 _'()-]{1,40}$`)

type profileFile struct {
	Name  string          `json:"name"`
	Job   string          `json:"job"`
	From  string          `json:"from"`
	Saved string          `json:"saved"`
	Data  json.RawMessage `json:"data"`
}

func profilesDir() string {
	exe, _ := os.Executable()
	return filepath.Join(filepath.Dir(exe), "profiles")
}

func profilePath(job, name string) string {
	return filepath.Join(profilesDir(), job+" - "+name+".json")
}

func listProfiles() []profileFile {
	out := []profileFile{}
	files, _ := filepath.Glob(filepath.Join(profilesDir(), "*.json"))
	for _, f := range files {
		if filepath.Base(f) == "auto.json" {
			continue
		}
		b, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		var p profileFile
		if json.Unmarshal(b, &p) == nil && p.Name != "" && p.Job != "" {
			p.Data = nil
			out = append(out, p)
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Job != out[j].Job {
			return out[i].Job < out[j].Job
		}
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
	})
	return out
}

func readProfile(job, name string) (profileFile, error) {
	var p profileFile
	b, err := os.ReadFile(profilePath(job, name))
	if err != nil {
		return p, err
	}
	err = json.Unmarshal(b, &p)
	return p, err
}

// auto.json: character -> job -> profile name that loads by itself.
func readAuto() map[string]map[string]string {
	m := map[string]map[string]string{}
	if b, err := os.ReadFile(filepath.Join(profilesDir(), "auto.json")); err == nil {
		json.Unmarshal(b, &m)
	}
	return m
}

func writeAuto(m map[string]map[string]string) error {
	os.MkdirAll(profilesDir(), 0o755)
	b, _ := json.MarshalIndent(m, "", "  ")
	return os.WriteFile(filepath.Join(profilesDir(), "auto.json"), b, 0o644)
}

// requestDump asks a character for its current setup and waits for the answer.
func (h *hub) requestDump(name string) (json.RawMessage, error) {
	ch := make(chan json.RawMessage, 1)
	h.mu.Lock()
	h.dumps[name] = ch
	h.mu.Unlock()
	defer func() { h.mu.Lock(); delete(h.dumps, name); h.mu.Unlock() }()
	if !h.send(name, "dump") {
		return nil, fmt.Errorf("%s isn't connected", name)
	}
	select {
	case d := <-ch:
		return d, nil
	case <-time.After(4 * time.Second):
		return nil, fmt.Errorf("%s didn't answer", name)
	}
}

// sendProfile puts a profile on a character, in parts (the addon reads UDP messages of up to 8 KB).
func (h *hub) sendProfile(name string, p profileFile) error {
	var data map[string]any
	if err := json.Unmarshal(p.Data, &data); err != nil {
		return err
	}
	data["name"] = p.Name
	b, _ := json.Marshal(data)
	text := string(b)
	const size = 6000
	parts := []string{}
	for len(text) > size {
		parts = append(parts, text[:size])
		text = text[size:]
	}
	parts = append(parts, text)
	h.mu.Lock()
	c, ok := h.chars[name]
	h.mu.Unlock()
	if !ok || c.addr == nil {
		return fmt.Errorf("%s isn't connected", name)
	}
	for i, part := range parts {
		msg := fmt.Sprintf("cfg %d/%d %s", i+1, len(parts), part)
		if _, err := h.conn.WriteToUDP([]byte(msg), c.addr); err != nil {
			return err
		}
	}
	return nil
}

// autoProfile: when a character shows up or changes job, load the profile set to load by itself.
func (h *hub) autoProfile(name, job string) {
	prof := readAuto()[name][job]
	if prof == "" {
		return
	}
	p, err := readProfile(job, prof)
	if err != nil {
		h.addLog("%s: profile \"%s\" for %s is missing (%v)", name, prof, job, err)
		return
	}
	time.Sleep(2 * time.Second) // let the addon finish setting the job up first
	if err := h.sendProfile(name, p); err != nil {
		h.addLog("%s is on %s: couldn't load profile \"%s\" (%v).", name, job, prof, err)
		return
	}
	h.addLog("%s is on %s: loaded profile \"%s\".", name, job, prof)
	h.markAutoReady(name, job, prof, 6*time.Second)
}

// "Load by itself" keeps the profile saved (Control 2.9.1, a player's report 2026-12-31: "the profile set for each
// char doesn't seem to save, have to reclick a few options, after a while it randomly defaults back"). The profile
// file used to stay as it was when saved, and loading it by itself at every app start and job change put back
// whatever had been changed since. Now, while a character is on the job with its "load by itself" profile on it,
// its setup is written into that profile: a few seconds after a change from the app, and every 30 seconds (only
// when something changed). Loading a different profile by hand stops this until the next job change.
const autoSaveEvery = 30 * time.Second

func (h *hub) markAutoReady(name, job, prof string, after time.Duration) {
	go func() {
		time.Sleep(after) // (the addon puts the profile on first)
		if readAuto()[name][job] != prof {
			return
		}
		h.mu.Lock()
		defer h.mu.Unlock()
		if h.jobs[name] != "" && h.jobs[name] != job {
			return // changed job meanwhile
		}
		if h.autoReady == nil {
			h.autoReady = map[string]string{}
		}
		h.autoReady[name] = job
	}()
}

func (h *hub) stopAutoSave(name string) {
	h.mu.Lock()
	delete(h.autoReady, name)
	h.mu.Unlock()
}

func (h *hub) autoSaveSoon(name string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if _, ok := h.autoReady[name]; !ok {
		return
	}
	if h.autoDue == nil {
		h.autoDue = map[string]time.Time{}
	}
	h.autoDue[name] = time.Now().Add(4 * time.Second)
}

func (h *hub) autoSaveLoop() {
	for range time.Tick(2 * time.Second) {
		h.autoSaveTick(time.Now())
	}
}

func (h *hub) autoSaveTick(now time.Time) {
	type due struct{ name, job string }
	var list []due
	h.mu.Lock()
	if h.autoDue == nil {
		h.autoDue = map[string]time.Time{}
	}
	for name, job := range h.autoReady {
		at, ok := h.autoDue[name]
		if !ok {
			at = now.Add(autoSaveEvery)
			h.autoDue[name] = at
		}
		if !now.Before(at) {
			list = append(list, due{name, job})
			h.autoDue[name] = now.Add(autoSaveEvery)
		}
	}
	h.mu.Unlock()
	for _, d := range list {
		h.autoSave(d.name, d.job)
	}
}

// autoSave writes the character's setup into its "load by itself" profile for this job, if it changed.
func (h *hub) autoSave(name, job string) bool {
	prof := readAuto()[name][job]
	if prof == "" {
		return false
	}
	data, err := h.requestDump(name)
	if err != nil {
		return false
	}
	var head struct {
		Job string `json:"job"`
	}
	json.Unmarshal(data, &head)
	if head.Job != job {
		return false // (changed job meanwhile)
	}
	p, err := readProfile(job, prof)
	if err != nil {
		return false
	}
	var a, b bytes.Buffer
	if json.Compact(&a, p.Data) == nil && json.Compact(&b, data) == nil && bytes.Equal(a.Bytes(), b.Bytes()) {
		return false // nothing changed
	}
	p.Data, p.Saved = data, time.Now().Format("2006-01-02 15:04")
	out, _ := json.MarshalIndent(p, "", "  ")
	if err := os.WriteFile(profilePath(job, prof), out, 0o644); err != nil {
		h.addLog("Couldn't keep profile \"%s\" saved: %v", prof, err)
		return false
	}
	return true
}

// saveProfileOf asks a character for its setup and writes it as profile name ("" = its "load by itself" profile for
// the job it's on, else "<Name> <JOB>", the name Save as suggests). Returns the job and the name used.
func (h *hub) saveProfileOf(char, name string) (string, string, error) {
	data, err := h.requestDump(char)
	if err != nil {
		return "", "", err
	}
	var head struct{ Job string `json:"job"` }
	json.Unmarshal(data, &head)
	if head.Job == "" {
		return "", "", fmt.Errorf("%s sent no job", char)
	}
	if name == "" {
		name = readAuto()[char][head.Job]
	}
	if name == "" {
		name = char + " " + head.Job
	}
	if !profileName.MatchString(name) {
		return head.Job, name, fmt.Errorf("profile names: letters, digits, spaces and - _ ' ( ), up to 40")
	}
	p := profileFile{Name: name, Job: head.Job, From: char, Saved: time.Now().Format("2006-01-02 15:04"), Data: data}
	os.MkdirAll(profilesDir(), 0o755)
	b, _ := json.MarshalIndent(p, "", "  ")
	if err := os.WriteFile(profilePath(p.Job, name), b, 0o644); err != nil {
		return head.Job, name, fmt.Errorf("couldn't write the profile: %v", err)
	}
	if readAuto()[char][p.Job] == name {
		h.markAutoReady(char, p.Job, name, 0)
	}
	return head.Job, name, nil
}

// onlineChars: the characters connected now (heard from in the last 5 s), sorted.
func (h *hub) onlineChars() []string {
	h.mu.Lock()
	defer h.mu.Unlock()
	var out []string
	for n, c := range h.chars {
		if c.addr != nil && !c.LastSeen.IsZero() && time.Since(c.LastSeen) < 5*time.Second {
			out = append(out, n)
		}
	}
	sort.Strings(out)
	return out
}

func (h *hub) handleProfiles(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	char, name, job := q.Get("char"), strings.TrimSpace(q.Get("name")), q.Get("job")
	reply := map[string]any{}
	fail := func(format string, a ...any) { reply["error"] = fmt.Sprintf(format, a...); h.addLog("%s", reply["error"]) }
	switch q.Get("do") {
	case "save":
		if !profileName.MatchString(name) {
			fail("Profile names: letters, digits, spaces and - _ ' ( ), up to 40.")
			break
		}
		job, _, err := h.saveProfileOf(char, name)
		if err != nil {
			fail("Couldn't save: %v", err)
			break
		}
		h.addLog("Saved %s's %s setup as profile \"%s\".", char, job, name)
	case "saveall":
		// 2.13.0 (his ask 2027-01-02, Profile bar: "also do add a save all"): every connected character's setup, each
		// into its "load by itself" profile for the job it's on, else "<Name> <JOB>"
		var done, failed []string
		for _, c := range h.onlineChars() {
			job, n, err := h.saveProfileOf(c, "")
			if err != nil {
				failed = append(failed, fmt.Sprintf("%s (%v)", c, err))
				continue
			}
			done = append(done, fmt.Sprintf("%s %s -> \"%s\"", c, job, n))
		}
		switch {
		case len(done) == 0 && len(failed) == 0:
			fail("Save all: no character is connected.")
		case len(failed) > 0:
			fail("Save all: couldn't save %s.", strings.Join(failed, ", "))
		}
		if len(done) > 0 {
			h.addLog("Saved all: %s.", strings.Join(done, ", "))
		}
		reply["saved"] = done
	case "load":
		p, err := readProfile(job, name)
		if err != nil {
			fail("No %s profile called \"%s\".", job, name)
			break
		}
		if err := h.sendProfile(char, p); err != nil {
			fail("Couldn't load: %v", err)
			break
		}
		h.addLog("Loaded profile \"%s\" (%s) on %s.", name, job, char)
		if readAuto()[char][job] == name {
			h.markAutoReady(char, job, name, 4*time.Second)
		} else {
			h.stopAutoSave(char) // (another profile on it now: its "load by itself" one is left as it was)
		}
	case "delete":
		if err := os.Remove(profilePath(job, name)); err != nil {
			fail("Couldn't delete \"%s\": %v", name, err)
			break
		}
		h.addLog("Deleted profile \"%s\" (%s).", name, job)
	case "auto":
		m := readAuto()
		if m[char] == nil {
			m[char] = map[string]string{}
		}
		if name == "" {
			delete(m[char], job)
			h.addLog("%s on %s: no profile loads by itself.", char, job)
		} else {
			m[char][job] = name
			h.addLog("%s on %s: profile \"%s\" loads by itself (and keeps your changes).", char, job, name)
		}
		writeAuto(m)
		h.stopAutoSave(char)
		if name != "" {
			// ticked while on that job: put it on now, so what is kept saved from here on is that profile
			h.mu.Lock()
			onJob := h.jobs[char] == job
			h.mu.Unlock()
			if p, err := readProfile(job, name); err == nil && onJob {
				if err := h.sendProfile(char, p); err == nil {
					h.addLog("Loaded profile \"%s\" (%s) on %s.", name, job, char)
					h.markAutoReady(char, job, name, 4*time.Second)
				}
			}
		}
	case "export":
		dest := saveDialog(shareDefaultName(job, name))
		if dest == "" {
			break // cancelled
		}
		if err := exportProfile(job, name, dest); err != nil {
			fail("Couldn't export: %v", err)
			break
		}
		h.addLog("Exported profile \"%s\" (%s) to %s - send that file to a friend.", name, job, dest)
	case "import":
		src := openDialog()
		if src == "" {
			break
		}
		p, err := importProfile(src)
		if err != nil {
			fail("Couldn't import: %v", err)
			break
		}
		reply["imported"] = map[string]string{"job": p.Job, "name": p.Name}
		h.addLog("Imported %s profile \"%s\". Load it on a character that's on %s.", p.Job, p.Name, p.Job)
	case "folder":
		os.MkdirAll(profilesDir(), 0o755)
		openFolder(profilesDir())
	}
	reply["profiles"] = listProfiles()
	reply["auto"] = readAuto()
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(reply)
}
