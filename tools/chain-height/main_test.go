package main

import (
	"encoding/binary"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/syndtr/goleveldb/leveldb"
)

// int64Value encodes like gogotypes.StdInt64Marshal.
func int64Value(v int64) []byte {
	if v == 0 {
		return nil
	}
	return binary.AppendUvarint([]byte{0x08}, uint64(v))
}

func newHome(t *testing.T, appToml, configToml string) string {
	t.Helper()
	home := t.TempDir()
	if err := os.MkdirAll(filepath.Join(home, "config"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(home, "data"), 0o755); err != nil {
		t.Fatal(err)
	}
	if appToml != "" {
		if err := os.WriteFile(filepath.Join(home, "config", "app.toml"), []byte(appToml), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if configToml != "" {
		if err := os.WriteFile(filepath.Join(home, "config", "config.toml"), []byte(configToml), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return home
}

func writeAppDB(t *testing.T, home string, kv map[string][]byte) {
	t.Helper()
	db, err := leveldb.OpenFile(filepath.Join(home, "data", "application.db"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	for k, v := range kv {
		if err := db.Put([]byte(k), v, nil); err != nil {
			t.Fatal(err)
		}
	}
}

func TestCommittedHeight(t *testing.T) {
	const height = 1800656
	home := newHome(t, "app-db-backend = \"\"\n[telemetry]\n", "db_backend = \"goleveldb\"\n")
	writeAppDB(t, home, map[string][]byte{
		latestVersionKey:                        int64Value(height),
		fmt.Sprintf(commitInfoKeyFmt, height):   {0x01},
		fmt.Sprintf(commitInfoKeyFmt, height-1): {0x01},
	})

	got, err := committedHeight(home)
	if err != nil {
		t.Fatal(err)
	}
	if got != height {
		t.Fatalf("got %d, want %d", got, height)
	}
}

func TestFreshVolume(t *testing.T) {
	home := newHome(t, "", "")
	got, err := committedHeight(home)
	if err != nil || got != 0 {
		t.Fatalf("got (%d, %v), want (0, nil)", got, err)
	}
}

func TestEmptyStore(t *testing.T) {
	home := newHome(t, "", "")
	writeAppDB(t, home, map[string][]byte{"other": {0x01}})
	got, err := committedHeight(home)
	if err != nil || got != 0 {
		t.Fatalf("got (%d, %v), want (0, nil)", got, err)
	}
}

func TestMissingCommitInfo(t *testing.T) {
	home := newHome(t, "", "")
	writeAppDB(t, home, map[string][]byte{latestVersionKey: int64Value(42)})
	if _, err := committedHeight(home); err == nil {
		t.Fatal("expected error when commit info for the latest version is missing")
	}
}

func TestLockedDatabase(t *testing.T) {
	home := newHome(t, "", "")
	db, err := leveldb.OpenFile(filepath.Join(home, "data", "application.db"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := committedHeight(home); err == nil {
		t.Fatal("expected error while another process holds the database")
	}
}

func TestUnsupportedBackend(t *testing.T) {
	home := newHome(t, "app-db-backend = \"pebbledb\"\n", "db_backend = \"goleveldb\"\n")
	if _, err := committedHeight(home); err == nil {
		t.Fatal("expected error for unsupported backend")
	}
	home = newHome(t, "", "db_backend = \"pebbledb\"\n")
	if _, err := committedHeight(home); err == nil {
		t.Fatal("expected error for unsupported backend")
	}
}

func TestDecodeInt64Value(t *testing.T) {
	for _, v := range []int64{0, 1, 127, 128, 2283000, 1 << 40} {
		got, err := decodeInt64Value(int64Value(v))
		if err != nil || got != v {
			t.Fatalf("decode(%d) = (%d, %v)", v, got, err)
		}
	}
	if _, err := decodeInt64Value([]byte{0x10, 0x01}); err == nil {
		t.Fatal("expected error for unexpected field")
	}
	if _, err := decodeInt64Value([]byte{0x08, 0x80}); err == nil {
		t.Fatal("expected error for truncated varint")
	}
}

// Exercise the actual LevelDB reader and shell reconciler together. This is
// stored-height selection, not a replay of the chain upgrades themselves.
func TestReconcilerWithApplicationDB(t *testing.T) {
	if _, err := exec.LookPath("jq"); err != nil {
		t.Fatal("jq is required for the reconciler integration test")
	}
	helper := filepath.Join(t.TempDir(), "structs-chain-height")
	build := exec.Command("go", "build", "-o", helper, ".")
	if output, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build height reader: %v\n%s", err, output)
	}
	reconciler, err := filepath.Abs("../../scripts/reconcile-cosmovisor-current.sh")
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		height int64
		want   string
	}{
		{3352998, "upgrades/v0.21.0"},
		{3352999, "upgrades/v0.22.0"},
		{3353000, "upgrades/v0.22.0"},
		{3621498, "upgrades/v0.22.0"},
		{3621499, "upgrades/v0.23.0"},
		{3621500, "upgrades/v0.23.0"},
		{4762999, "upgrades/v0.23.0"},
		{4795998, "upgrades/v0.23.0"},
		{4795999, "upgrades/v0.24.0"},
		{4796000, "upgrades/v0.24.0"},
	} {
		t.Run(fmt.Sprint(tc.height), func(t *testing.T) {
			home := newHome(t, "", "")
			writeAppDB(t, home, map[string][]byte{
				latestVersionKey:                         int64Value(tc.height),
				fmt.Sprintf(commitInfoKeyFmt, tc.height): {0x01},
			})
			if tc.height == 4795999 {
				writeUpgradeStore(t, home, tc.height, scheduledPlan(t, "v0.24.0", 4796000), 0)
			} else if tc.height == 4796000 {
				writeUpgradeStore(t, home, tc.height, nil, tc.height)
			}
			for _, plan := range []string{"v0.21.0", "v0.22.0", "v0.23.0", "v0.24.0"} {
				dir := filepath.Join(home, "cosmovisor", "upgrades", plan, "bin")
				if err := os.MkdirAll(dir, 0o755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(dir, "structsd"), []byte("#!/bin/sh\n"), 0o755); err != nil {
					t.Fatal(err)
				}
			}
			// A stale link must not override the committed DB, in either direction.
			link := filepath.Join(home, "cosmovisor", "current")
			initial := "upgrades/v0.24.0"
			if tc.want == initial {
				initial = "upgrades/v0.23.0"
			}
			if err := os.Symlink(initial, link); err != nil {
				t.Fatal(err)
			}
			cmd := exec.Command("bash", reconciler)
			cmd.Env = append(os.Environ(), "STRUCTS_PATH="+home, "STRUCTS_CHAIN_HEIGHT_CMD="+helper)
			if output, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("reconcile: %v\n%s", err, output)
			}
			if got, err := os.Readlink(link); err != nil || got != tc.want {
				t.Fatalf("current=%s err=%v want=%s", got, err, tc.want)
			}
			// A database lock makes height unknowable: leave current untouched
			// and return failure so start.sh cannot launch through a stale link.
			db, err := leveldb.OpenFile(filepath.Join(home, "data", "application.db"), nil)
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			cmd = exec.Command("bash", reconciler)
			cmd.Env = append(os.Environ(), "STRUCTS_PATH="+home, "STRUCTS_CHAIN_HEIGHT_CMD="+helper)
			if output, err := cmd.CombinedOutput(); err == nil || !strings.Contains(string(output), "refusing startup") {
				t.Fatalf("locked DB did not stop startup: %v\n%s", err, output)
			}
			if got, err := os.Readlink(link); err != nil || got != tc.want {
				t.Fatalf("locked DB changed current: %s %v", got, err)
			}
		})
	}
}
