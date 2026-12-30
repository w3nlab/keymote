package main

import (
	"context"
	"errors"
	"slices"
	"strconv"
	"strings"
)

type deliveryTarget struct {
	Chat, Topic, Version int64
}

type channelBinding struct {
	deliveryTarget
	ProjectID, TeamID string
	Users, Approvers  []string
}

type routeCatalog struct {
	ServerID string
	Bindings []channelBinding
}

func validID(id string) bool {
	return len(id) == 32 && strings.Trim(id, "0123456789abcdef") == ""
}

func (g *gateway) routes(ctx context.Context) (routeCatalog, error) {
	var config routeCatalog
	if err := g.call(ctx, "/v2/channels", nil, 0, "", &config); err != nil {
		return config, err
	}
	if !validID(config.ServerID) || (g.serverID != "" && g.serverID != config.ServerID) {
		return config, errors.New("server identity changed")
	}
	seen := make(map[[2]int64]bool)
	for _, route := range config.Bindings {
		key := [2]int64{route.Chat, route.Topic}
		if seen[key] || route.Chat >= 0 || route.Topic < 0 || route.Version < 1 ||
			!validID(route.ProjectID) || !validID(route.TeamID) {
			return config, errors.New("invalid project route")
		}
		seen[key] = true
	}
	return config, nil
}

// Pin before starting either HTTP or SSE. Never reuse a cursor against another server.
func (g *gateway) pinServer(ctx context.Context) error {
	config, err := g.routes(ctx)
	if err != nil {
		return err
	}
	g.serverID, g.project = config.ServerID, "v2-"+config.ServerID
	_, err = g.readCheckpoint()
	return err
}

func (g *gateway) forUser(ctx context.Context, chat, topic, uid int64, approval bool) (*gateway, error) {
	config, err := g.routes(ctx)
	if err != nil {
		return nil, err
	}
	userID := strconv.FormatInt(uid, 10)
	for _, route := range config.Bindings {
		if route.Chat != chat || route.Topic != topic {
			continue
		}
		if !slices.Contains(route.Users, userID) || (approval && !slices.Contains(route.Approvers, userID)) {
			return nil, statusError(403)
		}
		// Per-request copy. Concurrent webhooks never mutate shared routing state.
		scoped := *g
		scoped.binding, scoped.chat = route, chat
		return &scoped, nil
	}
	return nil, statusError(404)
}

func (g *gateway) taskPath() string {
	if g.multi {
		return "/v2/projects/" + g.binding.ProjectID + "/tasks"
	}
	return "/v1/tasks"
}

func (g *gateway) matches(t task) bool {
	if !g.multi {
		return t.Project == g.project
	}
	return t.ProjectID == g.binding.ProjectID && t.TeamID == g.binding.TeamID &&
		(t.Telegram == nil || (t.Telegram.Chat == g.chat && t.Telegram.Topic == g.binding.Topic))
}

func (g *gateway) label(t task) string {
	if !g.multi {
		return g.project
	}
	return t.Project + " / " + t.TeamName
}

func (g *gateway) deliverProjects(ctx context.Context, e event) error {
	if e.Version != 2 {
		return errors.New("invalid event version")
	}
	if e.TaskID == "" && e.Event.Type == "CUSTOM" && e.Event.Name == "access.changed" {
		return nil
	}
	if !validID(e.ProjectID) || !validID(e.TeamID) || !validID(e.TaskID) || len(e.Targets) == 0 {
		return errors.New("incomplete scoped event")
	}
	if _, notify := labels[e.Status]; !notify {
		return nil
	}
	config, err := g.routes(ctx)
	if err != nil {
		return err
	}
	c, err := g.readCheckpoint()
	if err != nil {
		return err
	}
	if c.PartialID != e.ID {
		c.PartialID, c.Delivered = e.ID, nil
	}
	for _, route := range config.Bindings {
		target := route.deliveryTarget
		if route.ProjectID != e.ProjectID || route.TeamID != e.TeamID ||
			!slices.Contains(e.Targets, target) || slices.Contains(c.Delivered, target) {
			continue
		}
		scoped := *g
		scoped.chat, scoped.binding = route.Chat, route
		if err := scoped.deliverTask(ctx, e); err != nil {
			return err
		}
		// A later destination can be rate limited. Acknowledge each successful
		// target independently before the common stream cursor moves forward.
		c.Delivered = append(c.Delivered, target)
		if err := g.save(c); err != nil {
			return err
		}
	}
	return nil
}
