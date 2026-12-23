// structs-chain-height prints the last block height committed by the
// application, read directly from $HOME/data/application.db.
//
// It is used by reconcile-cosmovisor-current.sh before cosmovisor starts, so
// the binary for the next block can be chosen from actual chain state instead
// of from upgrade-info.json. The database is opened read-only and must not be
// in use by a running node (goleveldb holds an exclusive lock).
//
// Output: the height (0 for a fresh volume). With --upgrade, append the
// status of that plan at the same commit. Read errors always exit non-zero.
package main

import (
	"bufio"
	"encoding/binary"
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	dbm "github.com/cosmos/cosmos-db"
	"github.com/syndtr/goleveldb/leveldb"
	"github.com/syndtr/goleveldb/leveldb/opt"
)

// Keys written by cosmossdk.io/store/rootmulti.
const (
	latestVersionKey = "s/latest"
	commitInfoKeyFmt = "s/%d"
)

func main() {
	home := flag.String("home", os.Getenv("STRUCTS_PATH"), "node home directory")
	upgrade := flag.String("upgrade", "", "check an x/upgrade plan (name:height)")
	watch := flag.String("watch-upgrade", "", "watch for a stalled handoff (name:height)")
	parent := flag.Int("watch-parent", 0, "expected supervisor PID")
	planPath := flag.String("plan-file", "", "validate x/upgrade JSON and print its name and height")
	flag.Parse()
	if *planPath != "" {
		raw, err := os.ReadFile(*planPath)
		if err != nil {
			fatal(err)
		}
		plan, err := parseDiskPlan(raw)
		if err != nil {
			// Distinguish malformed contents from unreadable files or I/O errors.
			fmt.Fprintln(os.Stderr, err)
			os.Exit(2)
		}
		fmt.Printf("%s\t%d\n", plan.Name, plan.Height)
		return
	}
	if *home == "" {
		fatal(errors.New("--home is required"))
	}
	if *watch != "" {
		if err := watchUpgrade(*home, *watch, *parent); err != nil {
			fatal(err)
		}
		return
	}

	height, status, err := readCommit(*home, *upgrade)
	if err != nil {
		fatal(err)
	}
	if *upgrade != "" {
		fmt.Println(height, status)
		return
	}
	fmt.Println(height)
}

func fatal(err error) {
	fmt.Fprintf(os.Stderr, "structs-chain-height: %v\n", err)
	os.Exit(1)
}

func committedHeight(home string) (int64, error) {
	height, _, err := readCommit(home, "")
	return height, err
}

func readCommit(home, upgrade string) (int64, string, error) {
	backend, err := dbBackend(home)
	if err != nil {
		return 0, "", err
	}
	if backend != "goleveldb" {
		return 0, "", fmt.Errorf("unsupported db backend %q (only goleveldb is supported)", backend)
	}

	dbPath := filepath.Join(home, "data", "application.db")
	if _, err := os.Stat(dbPath); errors.Is(err, os.ErrNotExist) {
		return 0, "before", nil
	} else if err != nil {
		return 0, "", err
	}

	db, err := dbm.NewGoLevelDBWithOpts("application", filepath.Dir(dbPath), &opt.Options{ReadOnly: true, ErrorIfMissing: true})
	if err != nil {
		return 0, "", fmt.Errorf("open %s: %w", dbPath, err)
	}
	defer db.Close()

	height, err := latestHeight(db.DB())
	if err != nil || upgrade == "" {
		return height, "", err
	}
	status, err := upgradeStatus(db, height, upgrade)
	return height, status, err
}

func latestHeight(db *leveldb.DB) (int64, error) {
	bz, err := db.Get([]byte(latestVersionKey), nil)
	if errors.Is(err, leveldb.ErrNotFound) {
		return 0, nil
	} else if err != nil {
		return 0, fmt.Errorf("read %s: %w", latestVersionKey, err)
	}

	height, err := decodeInt64Value(bz)
	if err != nil {
		return 0, fmt.Errorf("decode %s: %w", latestVersionKey, err)
	}
	if height < 0 {
		return 0, fmt.Errorf("negative committed height %d", height)
	}

	// The commit info for the latest version must exist; if it does not, the
	// database is not a consistent SDK store and the height cannot be trusted.
	if height > 0 {
		ok, err := db.Has([]byte(fmt.Sprintf(commitInfoKeyFmt, height)), nil)
		if err != nil {
			return 0, fmt.Errorf("read commit info for height %d: %w", height, err)
		}
		if !ok {
			return 0, fmt.Errorf("no commit info for committed height %d", height)
		}
	}

	return height, nil
}

// decodeInt64Value decodes a protobuf google.protobuf.Int64Value, which is how
// rootmulti stores the latest version (gogotypes.StdInt64Marshal).
func decodeInt64Value(bz []byte) (int64, error) {
	var value int64
	for len(bz) > 0 {
		tag, n := binary.Uvarint(bz)
		if n <= 0 {
			return 0, errors.New("malformed field tag")
		}
		bz = bz[n:]
		field, wireType := tag>>3, tag&0x7
		if field != 1 || wireType != 0 {
			return 0, fmt.Errorf("unexpected field %d (wire type %d)", field, wireType)
		}
		v, n := binary.Uvarint(bz)
		if n <= 0 {
			return 0, errors.New("malformed varint")
		}
		bz = bz[n:]
		value = int64(v)
	}
	return value, nil
}

// dbBackend mirrors the SDK: app.toml app-db-backend wins, then config.toml
// db_backend, then the goleveldb default.
func dbBackend(home string) (string, error) {
	appBackend, err := tomlString(filepath.Join(home, "config", "app.toml"), "app-db-backend")
	if err != nil {
		return "", err
	}
	if appBackend != "" {
		return appBackend, nil
	}
	cometBackend, err := tomlString(filepath.Join(home, "config", "config.toml"), "db_backend")
	if err != nil {
		return "", err
	}
	if cometBackend != "" {
		return cometBackend, nil
	}
	return "goleveldb", nil
}

// tomlString returns the value of a top-level string key, or "" if the file or
// key is absent.
func tomlString(path, key string) (string, error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	} else if err != nil {
		return "", err
	}
	defer f.Close()

	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if strings.HasPrefix(line, "[") {
			return "", nil
		}
		name, value, ok := strings.Cut(line, "=")
		if !ok || strings.TrimSpace(name) != key {
			continue
		}
		return strings.Trim(strings.TrimSpace(value), `"`), nil
	}
	return "", scanner.Err()
}
