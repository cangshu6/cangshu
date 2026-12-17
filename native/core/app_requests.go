package core

import (
	"context"
	"errors"
	"strings"
	"time"
)

type nativeReadRequest struct {
	sequence int64
	cancel   context.CancelFunc
	updated  time.Time
}

func validNativeRead(input nativeInput) bool {
	return input.Sequence > 0 && len(input.Session) > 0 && len(input.Session) <= 128 &&
		strings.IndexFunc(input.Session, func(r rune) bool {
			return !(r >= '0' && r <= '9' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || strings.ContainsRune("-_:.", r))
		}) < 0
}

func (engine *nativeEngine) beginRead(ctx context.Context, input nativeInput) (context.Context, func(), error) {
	if !validNativeRead(input) {
		return nil, nil, errors.New("请求标记无效")
	}
	engine.readMu.Lock()
	defer engine.readMu.Unlock()
	engine.prepareReadsLocked()
	previous := engine.reads[input.Session]
	if input.Sequence <= previous.sequence {
		return nil, nil, context.Canceled
	}
	// Check the cap BEFORE cancelling the previous same-session request:
	// a rejected new request must not kill the still-running old one.
	// A same-session active request is about to be replaced, so it does
	// not count against the cap.
	effective := engine.readCount
	if previous.cancel != nil {
		effective--
	}
	if effective >= 32 {
		return nil, nil, errors.New("正在处理的请求较多，请稍后重试")
	}
	// Registry cap is about remembered sessions, not live work: a sweep
	// over >128 modules (health check categories+catalog per module)
	// used to fill it with finished sessions and then every later
	// module failed busy for 15 minutes. Evict oldest finished
	// sessions to make room; only reject when 128 are genuinely live
	// (already bounded by the 32 active cap above, so this is a
	// defensive fallback).
	for len(engine.reads) >= 128 && previous.sequence == 0 {
		oldestKey := ""
		var oldest time.Time
		for key, request := range engine.reads {
			if request.cancel != nil {
				continue
			}
			if oldestKey == "" || request.updated.Before(oldest) {
				oldestKey, oldest = key, request.updated
			}
		}
		if oldestKey == "" {
			return nil, nil, errors.New("正在处理的请求较多，请稍后重试")
		}
		delete(engine.reads, oldestKey)
	}
	if previous.cancel != nil {
		previous.cancel()
	}
	work, cancel := context.WithCancel(ctx)
	engine.reads[input.Session] = nativeReadRequest{sequence: input.Sequence, cancel: cancel, updated: time.Now()}
	engine.readCount++
	finish := func() {
		cancel()
		engine.readMu.Lock()
		defer engine.readMu.Unlock()
		engine.readCount--
		if request := engine.reads[input.Session]; request.sequence == input.Sequence {
			request.cancel, request.updated = nil, time.Now()
			engine.reads[input.Session] = request
		}
	}
	return work, finish, nil
}

func (engine *nativeEngine) prepareReadsLocked() {
	if engine.reads == nil {
		engine.reads = map[string]nativeReadRequest{}
	}
	for key, request := range engine.reads {
		if request.cancel == nil && time.Since(request.updated) > 15*time.Minute {
			delete(engine.reads, key)
		}
	}
}

func (engine *nativeEngine) cancelRead(input nativeInput) {
	if !validNativeRead(input) {
		return
	}
	engine.readMu.Lock()
	defer engine.readMu.Unlock()
	engine.prepareReadsLocked()
	previous := engine.reads[input.Session]
	if input.Sequence < previous.sequence {
		return
	}
	if previous.cancel != nil {
		previous.cancel()
	}
	if len(engine.reads) < 128 || previous.sequence > 0 {
		engine.reads[input.Session] = nativeReadRequest{sequence: input.Sequence, updated: time.Now()}
	}
}
