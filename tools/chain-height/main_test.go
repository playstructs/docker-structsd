package main

import (
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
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
