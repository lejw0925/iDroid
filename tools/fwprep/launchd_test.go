// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/blacktop/go-plist"
)

func TestEnsureOwnJobs(t *testing.T) {
	root := t.TempDir()
	xpc := filepath.Join(root, "System/Library/xpc")
	if err := os.MkdirAll(xpc, 0o755); err != nil {
		t.Fatal(err)
	}
	cache := filepath.Join(xpc, "launchd.plist")
	firmware := map[string]any{"Label": "com.apple.lsd", "Program": "/usr/libexec/lsd"}
	if err := writePlist(cache, map[string]any{"LaunchDaemons": map[string]any{
		"/System/Library/LaunchDaemons/com.apple.lsd.plist": firmware}}); err != nil {
		t.Fatal(err)
	}
	if err := ensureOwnJobs(root); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(cache)
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]any
	if _, err := plist.Unmarshal(raw, &doc); err != nil {
		t.Fatal(err)
	}
	lds := doc["LaunchDaemons"].(map[string]any)
	if !reflect.DeepEqual(lds[installerJobKey], installerJob()) {
		t.Errorf("installer job = %#v", lds[installerJobKey])
	}
	if !reflect.DeepEqual(lds["/System/Library/LaunchDaemons/com.apple.lsd.plist"], firmware) {
		t.Errorf("firmware job changed: %#v", lds["/System/Library/LaunchDaemons/com.apple.lsd.plist"])
	}

	// Once there, the cache is left as it is.
	st, _ := os.Stat(cache)
	if err := os.Chtimes(cache, st.ModTime().Add(-3600e9), st.ModTime().Add(-3600e9)); err != nil {
		t.Fatal(err)
	}
	before, _ := os.Stat(cache)
	if err := ensureOwnJobs(root); err != nil {
		t.Fatal(err)
	}
	after, _ := os.Stat(cache)
	if !after.ModTime().Equal(before.ModTime()) {
		t.Error("the cache was written again")
	}
}

func TestEnsureOwnJobsNoCache(t *testing.T) {
	if err := ensureOwnJobs(t.TempDir()); err != nil {
		t.Fatal(err)
	}
}

func TestDNSJob(t *testing.T) {
	root := t.TempDir()
	cache := filepath.Join(root, "System/Library/xpc/launchd.plist")
	daemon := filepath.Join(root, "usr/libexec/idroid-dns")
	for _, file := range []string{cache, daemon} {
		if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	const service = "com.apple.dnssd.service"
	const control = "com.apple.mDNSResponder.control"
	mdns := map[string]any{"MachServices": map[string]any{service: true, control: true}}
	if err := writePlist(cache, map[string]any{"LaunchDaemons": map[string]any{mdnsJobKey: mdns}}); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(daemon, nil, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, installed := range []bool{true, true, false} {
		if !installed {
			if err := os.Remove(daemon); err != nil {
				t.Fatal(err)
			}
		}
		if err := ensureOwnJobs(root); err != nil {
			t.Fatal(err)
		}
		raw, err := os.ReadFile(cache)
		if err != nil {
			t.Fatal(err)
		}
		var doc map[string]any
		if _, err := plist.Unmarshal(raw, &doc); err != nil {
			t.Fatal(err)
		}
		jobs := doc["LaunchDaemons"].(map[string]any)
		services := jobs[mdnsJobKey].(map[string]any)["MachServices"].(map[string]any)
		job, ok := jobs[dnsJobKey].(map[string]any)
		if ok != installed || services[control] != true || (services[service] == true) == installed {
			t.Fatalf("installed=%t: DNS job %#v, mDNS services %#v", installed, job, services)
		}
		if installed && job["MachServices"].(map[string]any)[service] != true {
			t.Fatal("bridge did not claim DNS-SD")
		}
	}
}

func TestJobUpgradesPreparedLaunchdPolicy(t *testing.T) {
	root := t.TempDir()
	xpc := filepath.Join(root, "System/Library/xpc")
	state := filepath.Join(root, "private/var/db/com.apple.xpc.launchd")
	for _, dir := range []string{xpc, state} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	const assistant = "/System/Library/LaunchDaemons/com.apple.assistantd.plist"
	const custom = "/Library/LaunchDaemons/example.local.plist"
	cache := filepath.Join(xpc, "launchd.plist")
	original := map[string]any{"LaunchDaemons": map[string]any{
		assistant: map[string]any{
			"Label": "com.apple.assistantd", "RunAtLoad": true,
			"MachServices": map[string]any{"assistant": true},
		},
	}}
	live := map[string]any{"LaunchDaemons": map[string]any{
		custom: map[string]any{"Label": "example.local", "KeepAlive": true},
	}}
	if err := writePlist(cache+".orig", original); err != nil {
		t.Fatal(err)
	}
	if err := writePlist(cache, live); err != nil {
		t.Fatal(err)
	}
	stamp := filepath.Join(xpc, ".launchd.pruned")
	if err := os.WriteFile(stamp, []byte("p1-2-v3\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	disabled := filepath.Join(state, "disabled.plist")
	if err := writePlist(disabled, map[string]any{"com.apple.assistantd": true, "example.user-disabled": true}); err != nil {
		t.Fatal(err)
	}

	if err := jobCmd([]string{"-root", root}); err != nil {
		t.Fatal(err)
	}
	checkPlist := func(path string) map[string]any {
		t.Helper()
		var m map[string]any
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := plist.Unmarshal(raw, &m); err != nil {
			t.Fatal(err)
		}
		return m
	}
	jobs := checkPlist(cache)["LaunchDaemons"].(map[string]any)
	service, ok := jobs[assistant].(map[string]any)
	if !ok || service["MachServices"] == nil || service["RunAtLoad"] != nil {
		t.Fatalf("assistantd should be restored on demand: %#v", jobs[assistant])
	}
	if jobs[custom].(map[string]any)["KeepAlive"] != true || jobs[installerJobKey] == nil {
		t.Fatalf("local and iDroid jobs should be kept: %#v", jobs)
	}
	stateAfter := checkPlist(disabled)
	if stateAfter["com.apple.assistantd"] != nil || stateAfter["example.user-disabled"] != true {
		t.Fatalf("disabled overrides were not migrated: %#v", stateAfter)
	}
	if b, err := os.ReadFile(stamp); err != nil || string(b) != launchdPruneVersion {
		t.Fatalf("launchd policy stamp: got %q, err=%v", b, err)
	}
	for _, path := range []string{cache, disabled, stamp} {
		t.Run(filepath.Base(path), func(t *testing.T) {
			before, err := os.Stat(path)
			if err != nil {
				t.Fatal(err)
			}
			if err := jobCmd([]string{"-root", root}); err != nil {
				t.Fatal(err)
			}
			after, err := os.Stat(path)
			if err != nil || !os.SameFile(before, after) {
				t.Fatalf("second boot rewrote %s: %v", path, err)
			}
		})
	}
}
