package core

import (
	"context"
	"fmt"
	"testing"
)

// A sweep registering far more than 128 distinct read sessions in
// sequence (module health check over 154 modules) must not start
// failing busy once the registry fills with finished sessions.
func TestBeginReadSweepBeyondRegistryCap(t *testing.T) {
	engine := &nativeEngine{}
	ctx := context.Background()
	for i := 0; i < 400; i++ {
		_, finish, err := engine.beginRead(ctx, nativeInput{
			Session:  fmt.Sprintf("owner:categories-mod%d", i),
			Sequence: int64(i + 1),
		})
		if err != nil {
			t.Fatalf("session %d rejected: %v", i, err)
		}
		finish()
	}
	if len(engine.reads) > 128 {
		t.Fatalf("registry grew past cap: %d", len(engine.reads))
	}
	if engine.readCount != 0 {
		t.Fatalf("readCount leaked: %d", engine.readCount)
	}
}

// The active cap still applies: 32 live reads block the 33rd, and a
// rejected same-session replacement must not kill the running read.
func TestBeginReadActiveCap(t *testing.T) {
	engine := &nativeEngine{}
	ctx := context.Background()
	finishes := make([]func(), 0, 32)
	for i := 0; i < 32; i++ {
		_, finish, err := engine.beginRead(ctx, nativeInput{
			Session:  fmt.Sprintf("owner:lane-%d", i),
			Sequence: int64(i + 1),
		})
		if err != nil {
			t.Fatalf("live session %d rejected: %v", i, err)
		}
		finishes = append(finishes, finish)
	}
	if _, _, err := engine.beginRead(ctx, nativeInput{
		Session: "owner:lane-32", Sequence: 100,
	}); err == nil {
		t.Fatal("33rd live read was accepted")
	}
	// Same-session replacement replaces its own slot, so it fits.
	_, finish, err := engine.beginRead(ctx, nativeInput{
		Session: "owner:lane-0", Sequence: 101,
	})
	if err != nil {
		t.Fatalf("same-session replacement rejected: %v", err)
	}
	finish()
	for _, f := range finishes[1:] {
		f()
	}
}
