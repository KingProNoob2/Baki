package main

import (
	"crypto/subtle"
	"encoding/json"
	"net/http"
	"regexp"
	"strings"
)

var hexToken = regexp.MustCompile(`^[0-9a-fA-F]{32,200}$`)

type registerRequest struct {
	SchoolURL           string `json:"school_url"`
	Username            string `json:"username"`
	Password            string `json:"password"`
	DeviceToken         string `json:"device_token"`
	PreviousDeviceToken string `json:"previous_device_token"`
	Sandbox             bool   `json:"sandbox"`
	Marks               bool   `json:"marks"`
	Komens              bool   `json:"komens"`
	Noticeboard         bool   `json:"noticeboard"`
	Timetable           bool   `json:"timetable"`
	// Label is shown with each notification for this account on this device (optional).
	Label string `json:"label"`
	// AccountID is the app's own ID for the account, returned in each push (optional).
	AccountID string `json:"account_id"`
}

// device is the request's device, with its token lowercased and its label and account ID trimmed
// to 64 characters.
func (req registerRequest) device() Device {
	trimmed := func(s string) string {
		r := []rune(strings.TrimSpace(s))
		if len(r) > 64 {
			r = r[:64]
		}
		return string(r)
	}
	return Device{
		Token:     strings.ToLower(req.DeviceToken),
		Sandbox:   req.Sandbox,
		Label:     trimmed(req.Label),
		AccountID: trimmed(req.AccountID),
	}
}

func newAPI(cfg *Config, mgr *Manager) http.Handler {
	mux := http.NewServeMux()

	authed := func(next http.HandlerFunc) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
			if subtle.ConstantTimeCompare([]byte(got), []byte(cfg.APIKey)) != 1 {
				http.Error(w, "unauthorized", http.StatusUnauthorized)
				return
			}
			r.Body = http.MaxBytesReader(w, r.Body, 1<<16)
			next(w, r)
		}
	}

	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("ok"))
	})

	mux.HandleFunc("POST /v1/register", authed(func(w http.ResponseWriter, r *http.Request) {
		var req registerRequest
		if json.NewDecoder(r.Body).Decode(&req) != nil || req.SchoolURL == "" || req.Username == "" ||
			req.Password == "" || !hexToken.MatchString(req.DeviceToken) {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		schoolURL, err := validateSchoolURL(r.Context(), req.SchoolURL)
		if err != nil {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		// Check the login first so a typo is reported to the app right away.
		if err := NewClient(schoolURL, req.Username, req.Password).authenticate(r.Context()); err != nil {
			http.Error(w, "Bakaláři login failed", http.StatusForbidden)
			return
		}
		if err := mgr.Register(Registration{
			SchoolURL:   schoolURL,
			Username:    req.Username,
			Password:    req.Password,
			Marks:       req.Marks,
			Komens:      req.Komens,
			Noticeboard: req.Noticeboard,
			Timetable:   req.Timetable,
		}, req.device()); err != nil {
			http.Error(w, "internal error", http.StatusInternalServerError)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))

	mux.HandleFunc("POST /v1/update", authed(func(w http.ResponseWriter, r *http.Request) {
		var req registerRequest
		if json.NewDecoder(r.Body).Decode(&req) != nil || req.SchoolURL == "" || req.Username == "" ||
			!hexToken.MatchString(req.DeviceToken) ||
			(req.PreviousDeviceToken != "" && !hexToken.MatchString(req.PreviousDeviceToken)) {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		schoolURL, err := normalizeSchoolURL(req.SchoolURL)
		if err != nil {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		if !mgr.Update(schoolURL, req.Username, req.Marks, req.Komens, req.Noticeboard, req.Timetable,
			req.device(),
			strings.ToLower(req.PreviousDeviceToken)) {
			http.Error(w, "not registered", http.StatusNotFound)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))

	mux.HandleFunc("POST /v1/unregister", authed(func(w http.ResponseWriter, r *http.Request) {
		var req registerRequest
		if json.NewDecoder(r.Body).Decode(&req) != nil || req.SchoolURL == "" || req.Username == "" ||
			!hexToken.MatchString(req.DeviceToken) {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		schoolURL, err := normalizeSchoolURL(req.SchoolURL)
		if err != nil {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		mgr.Unregister(schoolURL, req.Username, strings.ToLower(req.DeviceToken))
		w.WriteHeader(http.StatusNoContent)
	}))

	return mux
}
