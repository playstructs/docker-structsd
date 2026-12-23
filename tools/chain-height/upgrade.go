package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
	"time"

	upgradetypes "cosmossdk.io/api/cosmos/upgrade/v1beta1"
	dbm "github.com/cosmos/cosmos-db"
	"github.com/cosmos/iavl"
	iavldb "github.com/cosmos/iavl/db"
	"google.golang.org/protobuf/proto"
)

// The SDK writes Plan with encoding/json (including a numeric int64 height).
// Accept the same field types and enforce its height-based ValidateBasic rules.
type diskPlan struct {
	Name                string           `json:"name"`
	Height              int64            `json:"height"`
	Time                time.Time        `json:"time"`
	Info                string           `json:"info"`
	UpgradedClientState *json.RawMessage `json:"upgraded_client_state"`
}

func parseDiskPlan(raw []byte) (diskPlan, error) {
	var plan diskPlan
	if err := json.Unmarshal(raw, &plan); err != nil {
		return diskPlan{}, err
	}
	if plan.Name == "" || strings.ContainsAny(plan.Name, "\x00\r\n\t") ||
		plan.Height <= 0 || !plan.Time.IsZero() || plan.UpgradedClientState != nil {
		return diskPlan{}, fmt.Errorf("invalid height-based upgrade plan")
	}
	return plan, nil
}

// Match rootmulti's store prefix and x/upgrade v0.2.0 PlanByte and DoneByte.
// Read the immutable IAVL root for s/latest, never the fast index, which
// may be ahead of the last complete commit after an interrupted block.
func upgradeTree(db dbm.DB) *iavl.MutableTree {
	store := dbm.NewPrefixDB(db, []byte("s/k:upgrade/"))
	return iavl.NewMutableTree(iavldb.NewWrapper(store), 64, true, iavl.NewNopLogger())
}

func parseUpgradeEntry(entry string) (string, int64, error) {
	name, rawHeight, _ := strings.Cut(entry, ":")
	at, err := strconv.ParseInt(rawHeight, 10, 64)
	if err != nil || name == "" || at <= 0 {
		return "", 0, fmt.Errorf("invalid upgrade entry %q", entry)
	}
	return name, at, nil
}

func upgradeStatus(db dbm.DB, committed int64, entry string) (string, error) {
	name, at, err := parseUpgradeEntry(entry)
	if err != nil {
		return "", err
	}
	if committed < at-1 {
		return "before", nil
	}
	tree, err := upgradeTree(db).GetImmutable(committed)
	if err != nil {
		return "", fmt.Errorf("open upgrade store at %d: %w", committed, err)
	}
	if committed == at-1 {
		raw, err := tree.Get([]byte{0})
		if err != nil {
			return "", err
		}
		if raw == nil {
			return "inactive", nil
		}
		var plan upgradetypes.Plan
		if err := proto.Unmarshal(raw, &plan); err != nil {
			return "", fmt.Errorf("decode scheduled upgrade: %w", err)
		}
		if plan.Name == "" || plan.Height <= committed {
			return "", fmt.Errorf("invalid scheduled upgrade %q at %d", plan.Name, plan.Height)
		}
		if plan.Name == name && plan.Height == at {
			return "scheduled", nil
		}
		return "inactive", nil
	}

	// After activation only the completed record authorizes the new binary.
	// Each key is 0x01 || big-endian height || name, ordered by height.
	// Indexed reads propagate IAVL node errors instead of treating a short
	// iterator as proof that a migration never ran.
	end, _, err := tree.GetWithIndex([]byte{2})
	if err != nil {
		return "", err
	}
	for i := end - 1; i >= 0; i-- {
		key, value, err := tree.GetByIndex(i)
		if err != nil {
			return "", err
		}
		if len(key) > 0 && key[0] != 1 {
			break
		}
		if len(key) < 10 || !bytes.Equal(value, []byte{1}) {
			return "", fmt.Errorf("invalid completed upgrade record")
		}
		if string(key[9:]) == name {
			if h := binary.BigEndian.Uint64(key[1:9]); h != uint64(at) {
				return "", fmt.Errorf("%s applied at %d, expected %d", name, h, at)
			}
			return "applied", nil
		}
	}
	return "inactive", nil
}
