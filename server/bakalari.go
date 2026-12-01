package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"sync"
	"time"
)

const maxBakalariBodyBytes = 10 << 20

var errAuthFailed = errors.New("authentication failed")

func normalizeSchoolURL(raw string) (string, error) {
	base := strings.TrimSpace(raw)
	if base == "" {
		return "", fmt.Errorf("empty school url")
	}
	if !strings.Contains(base, "://") {
		base = "https://" + base
	}
	u, err := url.Parse(base)
	if err != nil {
		return "", err
	}
	u.Scheme = strings.ToLower(u.Scheme)
	if u.Scheme != "http" && u.Scheme != "https" {
		return "", fmt.Errorf("unsupported scheme %q", u.Scheme)
	}
	if u.User != nil || u.Hostname() == "" {
		return "", fmt.Errorf("invalid host in school url")
	}
	u.Host = strings.ToLower(u.Host)
	u.Path = strings.TrimRight(u.Path, "/")
	u.RawPath = ""
	u.RawQuery = ""
	u.Fragment = ""
	return strings.TrimRight(u.String(), "/"), nil
}

func isBlockedIP(addr netip.Addr) bool {
	addr = addr.Unmap()
	return addr.IsLoopback() ||
		addr.IsPrivate() ||
		addr.IsLinkLocalUnicast() ||
		addr.IsLinkLocalMulticast() ||
		addr.IsUnspecified() ||
		addr.IsMulticast()
}

func validateSchoolURL(ctx context.Context, raw string) (string, error) {
	normalized, err := normalizeSchoolURL(raw)
	if err != nil {
		return "", err
	}
	u, err := url.Parse(normalized)
	if err != nil {
		return "", err
	}
	host := strings.ToLower(strings.TrimSuffix(u.Hostname(), "."))
	if host == "localhost" || strings.HasSuffix(host, ".localhost") ||
		strings.HasSuffix(host, ".local") || strings.HasSuffix(host, ".internal") {
		return "", fmt.Errorf("blocked host %q", host)
	}
	if addr, err := netip.ParseAddr(host); err == nil {
		if isBlockedIP(addr) {
			return "", fmt.Errorf("blocked ip %q", host)
		}
		return normalized, nil
	}
	if ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip", host); err == nil {
		for _, ip := range ips {
			if isBlockedIP(ip) {
				return "", fmt.Errorf("blocked resolved ip for %q", host)
			}
		}
	}
	return normalized, nil
}

// Client talks to one school's Bakaláři API and keeps its token fresh.
type Client struct {
	base, username, password string
	http                     *http.Client

	mu           sync.Mutex
	bearer       string
	refreshToken string
}

func NewClient(schoolURL, username, password string) *Client {
	base, err := normalizeSchoolURL(schoolURL)
	if err != nil {
		base = strings.TrimRight(strings.TrimSpace(schoolURL), "/")
		if !strings.HasPrefix(base, "http://") && !strings.HasPrefix(base, "https://") {
			base = "https://" + base
		}
	}
	return &Client{
		base:     base,
		username: username,
		password: password,
		http:     &http.Client{Timeout: 20 * time.Second},
	}
}

func (c *Client) tokenRequest(ctx context.Context, form url.Values) error {
	form.Set("client_id", "ANDR")
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.base+"/api/login", strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Accept-Language", "cs-CZ,cs;q=0.9")
	resp, err := c.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, maxBakalariBodyBytes))
	if resp.StatusCode == http.StatusBadRequest || resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		return fmt.Errorf("%w: HTTP %d", errAuthFailed, resp.StatusCode)
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("login: HTTP %d", resp.StatusCode)
	}
	var tok struct {
		AccessToken  string `json:"access_token"`
		RefreshToken string `json:"refresh_token"`
	}
	if err := json.Unmarshal(body, &tok); err != nil || tok.AccessToken == "" {
		return fmt.Errorf("login: unreadable token response")
	}
	c.bearer = tok.AccessToken
	if tok.RefreshToken != "" {
		c.refreshToken = tok.RefreshToken
	}
	return nil
}

// authenticate tries the refresh token first and falls back to the password.
func (c *Client) authenticate(ctx context.Context) error {
	if c.refreshToken != "" {
		err := c.tokenRequest(ctx, url.Values{"grant_type": {"refresh_token"}, "refresh_token": {c.refreshToken}})
		if err == nil {
			return nil
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		c.refreshToken = ""
	}
	return c.tokenRequest(ctx, url.Values{"grant_type": {"password"}, "username": {c.username}, "password": {c.password}})
}

func (c *Client) get(ctx context.Context, path, method string, out any) error {
	c.mu.Lock()
	defer c.mu.Unlock()

	do := func() (int, []byte, error) {
		req, err := http.NewRequestWithContext(ctx, method, c.base+path, nil)
		if err != nil {
			return 0, nil, err
		}
		req.Header.Set("Authorization", "Bearer "+c.bearer)
		req.Header.Set("Accept-Language", "cs-CZ,cs;q=0.9")
		resp, err := c.http.Do(req)
		if err != nil {
			return 0, nil, err
		}
		defer resp.Body.Close()
		body, err := io.ReadAll(io.LimitReader(resp.Body, maxBakalariBodyBytes))
		return resp.StatusCode, body, err
	}

	if c.bearer == "" {
		if err := c.authenticate(ctx); err != nil {
			return err
		}
	}
	status, body, err := do()
	if err == nil && status == http.StatusUnauthorized {
		c.bearer = ""
		if err = c.authenticate(ctx); err != nil {
			return err
		}
		status, body, err = do()
		if err == nil && status == http.StatusUnauthorized {
			c.bearer = ""
			return fmt.Errorf("%s: %w (HTTP %d)", path, errAuthFailed, status)
		}
	}
	if err != nil {
		return err
	}
	if status < 200 || status > 299 {
		return fmt.Errorf("%s: HTTP %d", path, status)
	}
	return json.Unmarshal(body, out)
}

type Subject struct {
	ID     string `json:"Id"`
	Abbrev string `json:"Abbrev"`
	Name   string `json:"Name"`
}

func (s Subject) Display() string {
	if s.Name != "" {
		return s.Name
	}
	return s.Abbrev
}

type Mark struct {
	ID       string `json:"Id"`
	MarkText string `json:"MarkText"`
	Caption  string `json:"Caption"`
	Theme    string `json:"Theme"`
	Weight   int    `json:"Weight"`
}

type MarksResponse struct {
	Subjects []struct {
		Marks   []Mark  `json:"Marks"`
		Subject Subject `json:"Subject"`
	} `json:"Subjects"`
}

type Message struct {
	ID           string `json:"Id"`
	Title        string `json:"Title"`
	Text         string `json:"Text"`
	Read         *bool  `json:"Read"`
	RelevantName string `json:"RelevantName"`
	Sender       struct {
		Name string `json:"Name"`
	} `json:"Sender"`
}

type MessagesResponse struct {
	Messages []Message `json:"Messages"`
}

type TimetableResponse struct {
	Hours []struct {
		ID      int    `json:"Id"`
		Caption string `json:"Caption"`
	} `json:"Hours"`
	Days []struct {
		Date  string `json:"Date"`
		Atoms []struct {
			HourID    int     `json:"HourId"`
			SubjectID string  `json:"SubjectId"`
			Change    *Change `json:"Change"`
		} `json:"Atoms"`
	} `json:"Days"`
	Subjects []Subject `json:"Subjects"`
}

type Change struct {
	ChangeType  string `json:"ChangeType"`
	Description string `json:"Description"`
	TypeName    string `json:"TypeName"`
}

func (c *Client) Marks(ctx context.Context) (*MarksResponse, error) {
	var r MarksResponse
	return &r, c.get(ctx, "/api/3/marks", "GET", &r)
}

func (c *Client) Messages(ctx context.Context, kind string) ([]Message, error) {
	var r MessagesResponse
	err := c.get(ctx, "/api/3/komens/messages/"+kind, "POST", &r)
	return r.Messages, err
}

func (c *Client) Timetable(ctx context.Context, date time.Time) (*TimetableResponse, error) {
	var r TimetableResponse
	return &r, c.get(ctx, "/api/3/timetable/actual?date="+date.Format("2006-01-02"), "GET", &r)
}
