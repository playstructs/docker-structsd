package main

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/syndtr/goleveldb/leveldb"
	"github.com/syndtr/goleveldb/leveldb/opt"
)

// Rotation can leave two journals awaiting replay at shutdown. The reader
// must recover the latest commit in the second one without changing either.
func TestCommittedHeightAcrossJournalRotation(t *testing.T) {
	const height = 4795999
	home := newHome(t, "", "")
	dir := filepath.Join(home, "data", "application.db")
	db, err := leveldb.OpenFile(dir, nil)
	if err != nil {
		t.Fatal(err)
	}
	commit := func(h int64) {
		t.Helper()
		batch := new(leveldb.Batch)
		batch.Put([]byte(latestVersionKey), int64Value(h))
		batch.Put([]byte(fmt.Sprintf(commitInfoKeyFmt, h)), []byte{1})
		if err := db.Write(batch, &opt.WriteOptions{Sync: true}); err != nil {
			t.Fatal(err)
		}
	}
	// Capture the exact boundary between two small, complete LevelDB records.
	// Splitting at that offset avoids racing the background compactor.
	first := filepath.Join(dir, "000001.log")
	second := filepath.Join(dir, "000002.log")
	commit(height - 1)
	info, err := os.Stat(first)
	if err != nil {
		t.Fatal(err)
	}
	commit(height)
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(first)
	if err != nil {
		t.Fatal(err)
	}
	split := info.Size()
	if split == 0 || split >= int64(len(data)) {
		t.Fatalf("expected two journal records, split=%d size=%d", split, len(data))
	}
	journals := map[string][]byte{first: data[:split], second: data[split:]}
	for path, record := range journals {
		if err := os.WriteFile(path, record, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	for range 2 {
		if got, err := committedHeight(home); err != nil || got != height {
			t.Fatalf("got (%d, %v), want (%d, nil)", got, err, height)
		}
	}
	for path, want := range journals {
		got, err := os.ReadFile(path)
		if err != nil || !bytes.Equal(got, want) {
			t.Fatalf("journal changed on read: %s, err=%v", path, err)
		}
	}
}
