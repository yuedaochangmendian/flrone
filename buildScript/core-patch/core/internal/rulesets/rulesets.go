package rulesets

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/sagernet/sing-box/adapter"
)

const (
	updateTimeout     = 60 * time.Second
	updateConcurrency = 5
)

// updatableRuleSet is the kernel's rule-set update surface. The MiChongs xiaoba
// kernel dropped adapter.UpdatableRuleSet; both of its rule-set types carry
// Update and UpdatedTime themselves, so the shape is declared here instead.
type updatableRuleSet interface {
	adapter.RuleSet
	Update(ctx context.Context) error
	UpdatedTime() time.Time
}

func UpdateAll(ctx context.Context, router adapter.Router) (updated int32, errorText string) {
	ctx, cancel := context.WithTimeout(ctx, updateTimeout)
	defer cancel()

	var resultMu sync.Mutex
	var failures []string
	slots := make(chan struct{}, updateConcurrency)
	var wg sync.WaitGroup
	for _, ruleSet := range router.RuleSets() {
		updatable, ok := ruleSet.(updatableRuleSet)
		if !ok {
			continue
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			slots <- struct{}{}
			defer func() { <-slots }()
			// A remote rule-set decoder is third-party code. A panic there used
			// to abort the process: this goroutine has no JNI/action dispatcher
			// above it. Recover here, report it like any other update failure,
			// and let the rest of the batch finish.
			func() {
				defer func() {
					if r := recover(); r != nil {
						resultMu.Lock()
						failures = append(failures, updatable.Name()+": panic: "+fmt.Sprint(r))
						resultMu.Unlock()
					}
				}()
				err := updatable.Update(ctx)
				resultMu.Lock()
				defer resultMu.Unlock()
				if err != nil {
					failures = append(failures, updatable.Name()+": "+err.Error())
					return
				}
				updated++
			}()
		}()
	}
	wg.Wait()
	slices.Sort(failures)
	return updated, strings.Join(failures, "\n")
}
