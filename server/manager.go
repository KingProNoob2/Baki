package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type Device struct {
	Token   string `json:"token"`
	Sandbox bool   `json:"sandbox"` // true for builds run from Xcode
	// Label names the account in this device's notifications, for phones with several accounts.
	Label string `json:"label,omitempty"`
	// AccountID is the app's ID for the account, sent back with each push so a tap opens it.
	AccountID string `json:"account_id,omitempty"`
}

// Registration is one Bakaláři account and the phones that should be notified about it.
type Registration struct {
	ID          string   `json:"id"`
	SchoolURL   string   `json:"school_url"`
	Username    string   `json:"username"`
	Password    string   `json:"password"`
	Marks       bool     `json:"marks"`
	Komens      bool     `json:"komens"`
	Noticeboard bool     `json:"noticeboard"`
	Timetable   bool     `json:"timetable"`
	Devices     []Device `json:"devices"`
}

func registrationID(schoolURL, username string) string {
	norm := strings.TrimRight(strings.TrimSpace(schoolURL), "/")
	if parsed, err := normalizeSchoolURL(schoolURL); err == nil {
		norm = parsed
	}
	sum := sha256.Sum256([]byte(strings.ToLower(norm) + "\n" + strings.ToLower(username)))
	return hex.EncodeToString(sum[:8])
}

type runningWatcher struct {
	cancel context.CancelFunc
	done   chan struct{}
}

// Manager owns all registrations and runs one watcher per account.
type Manager struct {
	ctx  context.Context
	cfg  *Config
	apns *APNs
	path string

	mu       sync.Mutex
	regs     map[string]*Registration
	watchers map[string]*runningWatcher
	draining map[string]<-chan struct{}
	wg       sync.WaitGroup
}

func NewManager(ctx context.Context, cfg *Config, apns *APNs) *Manager {
	m := &Manager{
		ctx:      ctx,
		cfg:      cfg,
		apns:     apns,
		path:     filepath.Join(cfg.DataDir, "registrations.json"),
		regs:     map[string]*Registration{},
		watchers: map[string]*runningWatcher{},
		draining: map[string]<-chan struct{}{},
	}
	return m
}

func (m *Manager) Start() {
	m.mu.Lock()
	defer m.mu.Unlock()
	if data, err := os.ReadFile(m.path); err == nil {
		var list []*Registration
		if json.Unmarshal(data, &list) == nil {
			for _, r := range list {
				m.regs[r.ID] = r
				m.startWatcherLocked(r)
			}
		}
	}
	log.Printf("loaded %d registration(s)", len(m.regs))
}

func (m *Manager) Wait() { m.wg.Wait() }

func writeJSONAtomic(path string, v any) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".tmp-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmp)
		}
	}()
	if err := f.Chmod(0o600); err != nil {
		_ = f.Close()
		return err
	}
	if _, err := f.Write(data); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		return err
	}
	cleanup = false
	return nil
}

func upsertDevice(devices []Device, device Device) []Device {
	out := append([]Device(nil), devices...)
	for i, d := range out {
		if d.Token == device.Token {
			out[i] = device
			return out
		}
	}
	return append(out, device)
}

func (m *Manager) saveLocked() error {
	list := make([]*Registration, 0, len(m.regs))
	for _, r := range m.regs {
		list = append(list, r)
	}
	if err := writeJSONAtomic(m.path, list); err != nil {
		log.Printf("save registrations: %v", err)
		return err
	}
	return nil
}

func (m *Manager) startWatcherLocked(r *Registration) {
	if m.ctx.Err() != nil {
		return
	}
	var prevDone <-chan struct{}
	if prev, ok := m.watchers[r.ID]; ok {
		prev.cancel()
		prevDone = prev.done
	} else if d, ok := m.draining[r.ID]; ok {
		prevDone = d
		delete(m.draining, r.ID)
	}
	ctx, cancel := context.WithCancel(m.ctx)
	done := make(chan struct{})
	m.watchers[r.ID] = &runningWatcher{cancel: cancel, done: done}
	regCopy := *r
	regCopy.Devices = append([]Device(nil), r.Devices...)
	m.wg.Add(1)
	go func() {
		defer m.wg.Done()
		defer close(done)
		if prevDone != nil {
			select {
			case <-prevDone:
			case <-ctx.Done():
				return
			}
		}
		if ctx.Err() != nil {
			return
		}
		w := NewWatcher(regCopy, m.apns, m.cfg.DataDir, m.DevicesFor, m.dropDevice)
		w.Run(ctx, time.Duration(m.cfg.PollSeconds)*time.Second)
	}()
}

// Register adds or updates an account and makes sure the device is subscribed to it.
func (m *Manager) Register(r Registration, device Device) error {
	r.ID = registrationID(r.SchoolURL, r.Username)
	m.mu.Lock()
	defer m.mu.Unlock()
	prev, hadPrev := m.regs[r.ID]
	if hadPrev {
		r.Devices = prev.Devices
	}
	r.Devices = upsertDevice(r.Devices, device)
	m.regs[r.ID] = &r
	if err := m.saveLocked(); err != nil {
		if hadPrev {
			m.regs[r.ID] = prev
		} else {
			delete(m.regs, r.ID)
		}
		return err
	}
	m.startWatcherLocked(&r)
	return nil
}

// Unregister removes a device; the account is dropped (and its watcher stopped) when none are left.
func (m *Manager) Unregister(schoolURL, username, token string) {
	m.dropDevice(registrationID(schoolURL, username), token)
}

func (m *Manager) dropDevice(id, token string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	r, ok := m.regs[id]
	if !ok {
		return
	}
	kept := r.Devices[:0:0]
	for _, d := range r.Devices {
		if d.Token != token {
			kept = append(kept, d)
		}
	}
	r.Devices = kept
	if len(kept) == 0 {
		var prevDone <-chan struct{}
		if prev, ok := m.watchers[id]; ok {
			prev.cancel()
			prevDone = prev.done
			delete(m.watchers, id)
		}
		delete(m.regs, id)
		statePath := filepath.Join(m.cfg.DataDir, "state-"+id+".json")
		if prevDone != nil {
			if m.ctx.Err() == nil {
				m.draining[id] = prevDone
				m.wg.Add(1)
				go func() {
					defer m.wg.Done()
					<-prevDone
					m.mu.Lock()
					if m.draining[id] == prevDone {
						delete(m.draining, id)
					}
					_, readded := m.regs[id]
					if !readded {
						_ = os.Remove(statePath)
					}
					m.mu.Unlock()
				}()
			}
		} else {
			_ = os.Remove(statePath)
		}
	}
	_ = m.saveLocked()
}

// DevicesFor returns the current devices of an account.
func (m *Manager) DevicesFor(id string) []Device {
	m.mu.Lock()
	defer m.mu.Unlock()
	if r, ok := m.regs[id]; ok {
		return append([]Device(nil), r.Devices...)
	}
	return nil
}

// Update changes the categories and device of an already registered account without needing the
// password. It requires the caller to match an existing device token (or previous token during rotation).
func (m *Manager) Update(schoolURL, username string, marks, komens, noticeboard, timetable bool, device Device, prevToken string) bool {
	id := registrationID(schoolURL, username)
	m.mu.Lock()
	defer m.mu.Unlock()
	old, ok := m.regs[id]
	if !ok {
		return false
	}

	hasCurrent := false
	prevIdx := -1
	for i, d := range old.Devices {
		if d.Token == device.Token {
			hasCurrent = true
		} else if prevToken != "" && d.Token == prevToken {
			prevIdx = i
		}
	}
	if !hasCurrent && prevIdx < 0 {
		return false
	}

	devices := make([]Device, 0, len(old.Devices))
	for i, d := range old.Devices {
		if d.Token == device.Token {
			devices = append(devices, device)
		} else if i == prevIdx {
			if !hasCurrent {
				devices = append(devices, device)
			}
		} else {
			devices = append(devices, d)
		}
	}

	r := *old
	r.Marks, r.Komens, r.Noticeboard, r.Timetable = marks, komens, noticeboard, timetable
	r.Devices = devices
	m.regs[id] = &r
	_ = m.saveLocked()
	m.startWatcherLocked(&r)
	return true
}
