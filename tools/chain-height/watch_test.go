package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/syndtr/goleveldb/leveldb"
)

func TestUpgradeWatchRequiresPersistentHalt(t *testing.T) {
	home := newHome(t, "", "")
	w := upgradeWatch{home: home, name: "v0.24.0", height: 4796000}
	db, err := leveldb.OpenFile(filepath.Join(home, "data", "application.db"), nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	info := filepath.Join(home, "data", "upgrade-info.json")
	write := func(data string) {
		t.Helper()
		if err := os.WriteFile(info+".new", []byte(data), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(info+".new", info); err != nil {
			t.Fatal(err)
		}
	}
	now := time.Now()
	for _, other := range []string{
		`{"name":"v0.23.0","height":3621500}`,
		`{"name":"v0.24.0","height":4763000}`,
		`{"name":"v0.24.0","height":"4796000"}`,
		`{"name":"v0.24.0","height":`,
	} {
		write(other)
		if w.stalled(now) || w.stalled(now.Add(time.Minute)) {
			t.Fatalf("unrelated or incomplete plan triggered recovery: %s", other)
		}
	}
	const plan = `{"name":"v0.24.0","height":4796000,"info":"{}"}`
	write(plan)
	if w.stalled(now) || w.stalled(now.Add(29*time.Second)) {
		t.Fatal("did not allow time for a normal handoff")
	}
	if err := os.Remove(info); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	if w.stalled(now) {
		t.Fatal("removed plan triggered recovery")
	}
	write(plan)
	if w.stalled(now) || !w.stalled(now.Add(30*time.Second)) {
		t.Fatal("expected recovery only after a fresh grace period with the writer still active")
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	if w.stalled(now.Add(time.Hour)) {
		t.Fatal("must not interrupt backup after the daemon exits")
	}
}

func TestUpgradeWatchSupervisorAndCurrent(t *testing.T) {
	home := newHome(t, "", "")
	if err := watchUpgrade(home, "v0.24.0:4796000", os.Getpid()); err == nil {
		t.Fatal("accepted a non-parent supervisor")
	}
	w := upgradeWatch{home: home, name: "v0.24.0"}
	dir := filepath.Join(home, "cosmovisor")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "current")
	for target, want := range map[string]bool{
		"upgrades/v0.23.0":                     false,
		"upgrades/v0.24.0":                     true,
		filepath.Join(dir, "upgrades/v0.24.0"): true,
	} {
		if err := os.Symlink(target, link); err != nil {
			t.Fatal(err)
		}
		if w.selected() != want {
			t.Fatalf("current -> %s, want selected=%t", target, want)
		}
		if err := os.Remove(link); err != nil {
			t.Fatal(err)
		}
	}
}
