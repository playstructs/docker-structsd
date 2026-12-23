package main

import (
	"encoding/binary"
	"fmt"
	"path/filepath"
	"testing"

	upgradetypes "cosmossdk.io/api/cosmos/upgrade/v1beta1"
	dbm "github.com/cosmos/cosmos-db"
	"google.golang.org/protobuf/proto"
)

func scheduledPlan(t *testing.T, name string, at int64) []byte {
	t.Helper()
	raw, err := proto.Marshal(&upgradetypes.Plan{Name: name, Height: at, Info: "{}"})
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

func writeUpgradeStore(t *testing.T, home string, height int64, scheduled []byte, done int64) {
	t.Helper()
	db, err := dbm.NewGoLevelDB("application", filepath.Join(home, "data"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	tree := upgradeTree(db)
	tree.SetInitialVersion(uint64(height))
	write := func(key, value []byte) {
		if _, err := tree.Set(key, value); err != nil {
			t.Fatal(err)
		}
	}
	completed := func(name string, at int64) {
		key := binary.BigEndian.AppendUint64([]byte{1}, uint64(at))
		write(append(key, name...), []byte{1})
	}
	completed("v0.23.0", 3621500)
	if scheduled != nil {
		write([]byte{0}, scheduled)
	}
	if done != 0 {
		completed("v0.24.0", done)
	}
	if _, version, err := tree.SaveVersion(); err != nil || version != height {
		t.Fatalf("save IAVL version %d: got %d, %v", height, version, err)
	}
}

func TestUpgradeAuthorization(t *testing.T) {
	const at = 4796000
	for _, test := range []struct {
		name   string
		height int64
		plan   []byte
		done   int64
		want   string
	}{
		{"absent", at - 1, nil, 0, "inactive"},
		{"postponed", at - 1, scheduledPlan(t, "v0.24.0", at+100), 0, "inactive"},
		{"different", at - 1, scheduledPlan(t, "v0.25.0", at), 0, "inactive"},
		{"scheduled", at - 1, scheduledPlan(t, "v0.24.0", at), 0, "scheduled"},
		{"corrupt", at - 1, []byte{0xff}, 0, ""},
		{"unapplied", at + 20, nil, 0, "inactive"},
		{"wrong-height", at + 20, nil, 4763000, ""},
		{"completed", at + 20, nil, at, "applied"},
		{"missing-version", at + 20, nil, -1, ""},
	} {
		t.Run(test.name, func(t *testing.T) {
			home := newHome(t, "", "")
			writeAppDB(t, home, map[string][]byte{
				latestVersionKey: int64Value(test.height),
				fmt.Sprintf(commitInfoKeyFmt, test.height): {1},
			})
			if test.done >= 0 {
				writeUpgradeStore(t, home, test.height, test.plan, test.done)
			}
			height, got, err := readCommit(home, "v0.24.0:4796000")
			if (test.want == "") != (err != nil) || got != test.want || height != test.height {
				t.Fatalf("got %d %q %v, expected %d %q", height, got, err, test.height, test.want)
			}
		})
	}
}
