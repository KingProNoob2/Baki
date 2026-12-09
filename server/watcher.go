package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"log"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var (
	reBlockBreak = regexp.MustCompile(`(?i)<br\s*/?>|</p>|</div>|</tr>|<li[^>]*>`)
	reHTMLTag    = regexp.MustCompile(`<[^>]+>`)
	reWhitespace = regexp.MustCompile(`\s+`)
)

func cleanHTMLText(s string) string {
	if s == "" {
		return ""
	}
	s = reBlockBreak.ReplaceAllString(s, " ")
	s = reHTMLTag.ReplaceAllString(s, "")
	s = html.UnescapeString(s)
	s = strings.ReplaceAll(s, "\u00a0", " ")
	s = reWhitespace.ReplaceAllString(s, " ")
	return strings.TrimSpace(s)
}

func truncateRunes(s string, max int) string {
	r := []rune(s)
	if len(r) <= max {
		return s
	}
	return strings.TrimSpace(string(r[:max])) + "…"
}

// State remembers what was already seen. A nil set means "first run": the current content is
// stored silently so you aren't flooded with your whole history.
type State struct {
	Marks       map[string]bool `json:"marks"`
	Komens      map[string]bool `json:"komens"`
	Noticeboard map[string]bool `json:"noticeboard"`
	Changes     map[string]bool `json:"changes"`
}

type Watcher struct {
	reg      Registration
	client   *Client
	apns     *APNs
	path     string
	state    State
	devices  func(id string) []Device
	dropDead func(id, token string)
}

func NewWatcher(reg Registration, apns *APNs, dataDir string, devices func(id string) []Device, dropDead func(id, token string)) *Watcher {
	w := &Watcher{
		reg:      reg,
		client:   NewClient(reg.SchoolURL, reg.Username, reg.Password),
		apns:     apns,
		path:     filepath.Join(dataDir, "state-"+reg.ID+".json"),
		devices:  devices,
		dropDead: dropDead,
	}
	if data, err := os.ReadFile(w.path); err == nil {
		_ = json.Unmarshal(data, &w.state)
	}
	return w
}

func (w *Watcher) save() {
	if err := writeJSONAtomic(w.path, w.state); err != nil {
		w.logf("save state: %v", err)
	}
}

func (w *Watcher) Run(ctx context.Context, every time.Duration) {
	authBackoff := time.Duration(0)
	nextDelay := func(err error) time.Duration {
		if errors.Is(err, errAuthFailed) {
			if authBackoff == 0 {
				authBackoff = max(every, 5*time.Minute)
			} else {
				authBackoff = min(authBackoff*2, time.Hour)
			}
			return authBackoff
		}
		authBackoff = 0
		return every
	}

	delay := nextDelay(w.check(ctx))
	for {
		timer := time.NewTimer(delay)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
			delay = nextDelay(w.check(ctx))
		}
	}
}

func (w *Watcher) logf(format string, args ...any) {
	log.Printf("[%s@%s] %s", w.reg.Username, w.reg.SchoolURL, fmt.Sprintf(format, args...))
}

// send pushes to every device of the account. It reports success if at least one delivery worked
// (or there is nobody to notify), so an item isn't retried forever because one phone is gone.
func (w *Watcher) send(ctx context.Context, title, subtitle, message string, t Target) bool {
	if ctx.Err() != nil {
		return false
	}
	devices := w.devices(w.reg.ID)
	if len(devices) == 0 {
		return true
	}
	delivered := false
	for _, d := range devices {
		if ctx.Err() != nil {
			return delivered
		}
		err := w.apns.Send(ctx, d, title, subtitle, message, t)
		switch {
		case err == nil:
			delivered = true
		case errors.Is(err, errDeadToken):
			w.dropDead(w.reg.ID, d.Token)
		case ctx.Err() == nil:
			w.logf("push failed: %v", err)
		}
	}
	return delivered
}

func (w *Watcher) check(ctx context.Context) error {
	var authErr error
	if w.reg.Marks && ctx.Err() == nil {
		if r, err := w.client.Marks(ctx); err != nil {
			if ctx.Err() == nil {
				w.logf("marks: %v", err)
			}
			if errors.Is(err, errAuthFailed) {
				authErr = err
			}
		} else {
			w.processMarks(ctx, r)
		}
	}
	if authErr == nil && w.reg.Komens && ctx.Err() == nil {
		if m, err := w.client.Messages(ctx, "received"); err != nil {
			if ctx.Err() == nil {
				w.logf("komens: %v", err)
			}
			if errors.Is(err, errAuthFailed) {
				authErr = err
			}
		} else {
			w.processMessages(ctx, m, &w.state.Komens, "Komens", "komens", true)
		}
	}
	if authErr == nil && w.reg.Noticeboard && ctx.Err() == nil {
		if m, err := w.client.Messages(ctx, "noticeboard"); err != nil {
			if ctx.Err() == nil {
				w.logf("noticeboard: %v", err)
			}
			if errors.Is(err, errAuthFailed) {
				authErr = err
			}
		} else {
			w.processMessages(ctx, m, &w.state.Noticeboard, "Nástěnka", "noticeboard", false)
		}
	}
	if authErr == nil && w.reg.Timetable && ctx.Err() == nil {
		if err := w.processTimetable(ctx); errors.Is(err, errAuthFailed) {
			authErr = err
		}
	}
	w.save()
	return authErr
}

// diffNew returns the ids not in *seen and updates *seen. Only ids that were delivered are
// remembered, so a failed publish is retried on the next poll. On the first run (*seen == nil)
// everything is recorded silently.
func diffNew(seen *map[string]bool, ids []string, deliver func(id string) bool) {
	first := *seen == nil
	if first {
		*seen = map[string]bool{}
	}
	for _, id := range ids {
		if (*seen)[id] {
			continue
		}
		if first || deliver(id) {
			(*seen)[id] = true
		}
	}
}

var czechWeekdays = []string{"Ne", "Po", "Út", "St", "Čt", "Pá", "So"}

func localizeCzechChange(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	lower := strings.ToLower(trimmed)
	exact := map[string]string{
		"canceled":       "Zrušeno",
		"cancelled":      "Zrušeno",
		"removed":        "Odpadá",
		"added":          "Přidaná hodina",
		"room":           "Změna místnosti",
		"substitution":   "Suplování",
		"change":         "Změna výuky",
		"change of room": "Změna místnosti",
		"room change":    "Změna místnosti",
		"event":          "Akce",
		"holiday":        "Prázdniny",
		"director's day": "Ředitelské volno",
		"director day":   "Ředitelské volno",
		"moved":          "Přesunuto",
		"changed":        "Změněno",
	}
	if mapped, ok := exact[lower]; ok {
		return mapped
	}
	prefixes := []struct {
		prefix      string
		replacement string
	}{
		{"change of room:", "Změna místnosti:"},
		{"room change:", "Změna místnosti:"},
		{"change of room ", "Změna místnosti "},
		{"room change ", "Změna místnosti "},
		{"substitution:", "Suplování:"},
		{"substitution ", "Suplování "},
		{"canceled:", "Zrušeno:"},
		{"cancelled:", "Zrušeno:"},
		{"canceled ", "Zrušeno "},
		{"cancelled ", "Zrušeno "},
		{"removed:", "Odpadá:"},
		{"removed ", "Odpadá "},
		{"added:", "Přidáno:"},
		{"added ", "Přidáno "},
		{"moved to:", "Přesunuto na:"},
		{"moved from:", "Přesunuto z:"},
		{"merged with:", "Spojeno s:"},
		{"joined with:", "Spojeno s:"},
		{"replaced by:", "Nahrazeno:"},
		{"changed to:", "Změněno na:"},
		{"event:", "Akce:"},
	}
	for _, p := range prefixes {
		if strings.HasPrefix(lower, p.prefix) {
			suffix := strings.TrimSpace(trimmed[len(p.prefix):])
			if suffix == "" {
				return strings.TrimRight(p.replacement, ": ")
			}
			return p.replacement + " " + suffix
		}
	}
	return trimmed
}

func formatCzechDay(dateStr string, now time.Time) string {
	t, err := time.ParseInLocation("2006-01-02", dateStr, now.Location())
	if err != nil {
		return dateStr
	}
	todayStr := now.Format("2006-01-02")
	if dateStr == todayStr {
		return "Dnes"
	}
	if dateStr == now.AddDate(0, 0, 1).Format("2006-01-02") {
		return "Zítra"
	}
	return fmt.Sprintf("%s %d. %d.", czechWeekdays[t.Weekday()], t.Day(), t.Month())
}

func (w *Watcher) processMarks(ctx context.Context, r *MarksResponse) {
	type item struct {
		subject string
		mark    Mark
	}
	byID := map[string]item{}
	var ids []string
	for _, s := range r.Subjects {
		for _, m := range s.Marks {
			byID[m.ID] = item{s.Subject.Display(), m}
			ids = append(ids, m.ID)
		}
	}
	diffNew(&w.state.Marks, ids, func(id string) bool {
		it := byID[id]
		subject := strings.TrimSpace(it.subject)
		markText := strings.TrimSpace(it.mark.MarkText)
		var title string
		switch {
		case subject != "" && markText != "":
			title = subject + ": " + markText
		case subject != "":
			title = subject
		case markText != "":
			title = "Nová známka: " + markText
		default:
			title = "Nová známka"
		}

		detail := strings.TrimSpace(it.mark.Caption)
		if detail == "" {
			detail = strings.TrimSpace(it.mark.Theme)
		}
		detail = truncateRunes(detail, 140)
		var body string
		switch {
		case detail != "" && it.mark.Weight > 0:
			body = fmt.Sprintf("%s (váha %d)", detail, it.mark.Weight)
		case detail != "":
			body = detail
		case it.mark.Weight > 0:
			body = fmt.Sprintf("Váha %d", it.mark.Weight)
		default:
			body = "Nová známka"
		}
		return w.send(ctx, title, "", truncateRunes(body, 160), Target{Route: "marks", ID: id})
	})
}

func (w *Watcher) processMessages(ctx context.Context, msgs []Message, seen *map[string]bool, label, route string, skipRead bool) {
	byID := map[string]Message{}
	var ids []string
	for _, m := range msgs {
		byID[m.ID] = m
		ids = append(ids, m.ID)
	}
	diffNew(seen, ids, func(id string) bool {
		m := byID[id]
		if skipRead && m.Read != nil && *m.Read {
			return true
		}
		sender := strings.TrimSpace(m.Sender.Name)
		if sender == "" {
			sender = strings.TrimSpace(m.RelevantName)
		}
		subject := strings.TrimSpace(m.Title)
		preview := truncateRunes(cleanHTMLText(m.Text), 140)

		var title, subtitle, body string
		if route == "noticeboard" {
			title = "Nástěnka"
			switch {
			case subject != "" && preview != "":
				subtitle = subject
			case sender != "" && (preview != "" || subject != ""):
				subtitle = sender
			}
			switch {
			case preview != "":
				body = preview
			case subject != "":
				body = subject
			case sender != "":
				body = sender
			default:
				body = "Nový příspěvek"
			}
		} else {
			title = sender
			if title == "" {
				title = label
			}
			if subject != "" && preview != "" {
				subtitle = subject
			}
			switch {
			case preview != "":
				body = preview
			case subject != "":
				body = subject
			default:
				body = "Nová zpráva"
			}
		}
		return w.send(ctx, title, subtitle, body, Target{Route: route, ID: id})
	})
}

func (w *Watcher) processTimetable(ctx context.Context) error {
	now := time.Now()
	var weeks []*TimetableResponse
	for _, d := range []time.Time{now, now.AddDate(0, 0, 7)} {
		r, err := w.client.Timetable(ctx, d)
		if err != nil {
			if ctx.Err() == nil {
				w.logf("timetable: %v", err)
			}
			return err
		}
		weeks = append(weeks, r)
	}

	type timetableAlert struct {
		day      string
		subtitle string
		body     string
	}
	today := now.Format("2006-01-02")
	byID := map[string]timetableAlert{}
	var ids []string
	for _, r := range weeks {
		subjects := map[string]string{}
		for _, s := range r.Subjects {
			subjects[s.ID] = s.Display()
		}
		hours := map[int]string{}
		for _, h := range r.Hours {
			hours[h.ID] = h.Caption
		}
		for _, day := range r.Days {
			date := day.Date
			if len(date) >= 10 {
				date = date[:10]
			}
			if date < today {
				continue
			}
			dayLabel := formatCzechDay(date, now)
			for _, a := range day.Atoms {
				if a.Change == nil {
					continue
				}
				desc := strings.TrimSpace(a.Change.Description)
				if desc == "" {
					desc = strings.TrimSpace(a.Change.TypeName)
				}
				if desc == "" {
					desc = strings.TrimSpace(a.Change.ChangeType)
				}
				id := fmt.Sprintf("%s|%d|%s|%s|%s", date, a.HourID, a.SubjectID, strings.TrimSpace(a.Change.ChangeType), desc)
				desc = localizeCzechChange(desc)
				prefix := ""
				if h := strings.TrimSpace(hours[a.HourID]); h != "" {
					prefix = h + ". hod. "
				}
				name := strings.TrimSpace(subjects[a.SubjectID])
				detail := desc
				if name != "" && desc != "" {
					detail = name + " – " + desc
				} else if name != "" {
					detail = name
				} else if detail == "" {
					detail = "Změna"
				}
				byID[id] = timetableAlert{
					day:      date,
					subtitle: dayLabel,
					body:     truncateRunes(prefix+detail, 160),
				}
				ids = append(ids, id)
			}
		}
	}
	diffNew(&w.state.Changes, ids, func(id string) bool {
		alert := byID[id]
		return w.send(ctx, "Změna rozvrhu", alert.subtitle, alert.body, Target{Route: "timetable", Day: alert.day})
	})
	// Drop changes for days that are over, so the state doesn't grow forever.
	for id := range w.state.Changes {
		if len(id) >= 10 && id[:10] < today {
			delete(w.state.Changes, id)
		}
	}
	return nil
}
