package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

// A consensus halt can leave the old daemon alive. Cosmovisor waits for
// RPC to report the upgrade height, so a broken status query can prevent
// both the handoff and Docker's normal restart path.
func watchUpgrade(home, entry string, parent int) error {
	name, height, err := parseUpgradeEntry(entry)
	if err != nil {
		return err
	}
	if parent <= 0 || parent != os.Getppid() {
		return fmt.Errorf("expected the direct supervisor PID, got %d", parent)
	}
	w := upgradeWatch{home: home, name: name, height: height}
	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()
	for now := range ticker.C {
		if os.Getppid() != parent || w.selected() {
			return nil
		}
		if !w.stalled(now) {
			continue
		}
		// Recheck for a concurrent switch. Only signal the direct parent
		// that exec'd from start.sh. Reconciliation verifies committed
		// state on restart before any change of binary.
		if !w.stalled(time.Now()) {
			continue
		}
		if w.selected() || os.Getppid() != parent {
			return nil
		}
		fmt.Fprintf(os.Stderr, "Upgrade %s still pending after 30s with application.db locked, stopping Cosmovisor for restart\n", entry)
		return syscall.Kill(parent, syscall.SIGTERM)
	}
	return nil
}

type upgradeWatch struct {
	home, name string
	height     int64
	last       os.FileInfo
	pending    time.Time
}

func (w *upgradeWatch) selected() bool {
	dir := filepath.Join(w.home, "cosmovisor")
	target, err := os.Readlink(filepath.Join(dir, "current"))
	if err != nil {
		return false
	}
	if !filepath.IsAbs(target) {
		target = filepath.Join(dir, target)
	}
	return filepath.Clean(target) == filepath.Join(dir, "upgrades", w.name)
}

func (w *upgradeWatch) stalled(now time.Time) bool {
	path := filepath.Join(w.home, "data", "upgrade-info.json")
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() {
		w.last, w.pending = nil, time.Time{}
		return false
	}
	if w.last == nil || !os.SameFile(info, w.last) || info.Size() != w.last.Size() || !info.ModTime().Equal(w.last.ModTime()) {
		w.pending = time.Time{}
		data, err := os.ReadFile(path)
		if err != nil {
			return false
		}
		w.last = info
		plan, err := parseDiskPlan(data)
		if err == nil && plan.Name == w.name && plan.Height == w.height {
			w.pending = now
		}
	}
	if w.pending.IsZero() || now.Sub(w.pending) < 30*time.Second {
		return false
	}
	// An exited daemon has released its exclusive LevelDB lock. Don't
	// interrupt Cosmovisor while it backs up data or runs a pre-upgrade hook.
	lock, err := os.Open(filepath.Join(w.home, "data", "application.db", "LOCK"))
	if err != nil {
		return false
	}
	defer lock.Close()
	return errors.Is(syscall.Flock(int(lock.Fd()), syscall.LOCK_SH|syscall.LOCK_NB), syscall.EWOULDBLOCK)
}
