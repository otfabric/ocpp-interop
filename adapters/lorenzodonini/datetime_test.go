// SPDX-License-Identifier: MIT
package main

import (
	"encoding/json"
	"testing"

	types16 "github.com/lorenzodonini/ocpp-go/ocpp1.6/types"
	types201 "github.com/lorenzodonini/ocpp-go/ocpp2.0.1/types"
)

// A date-time goes out with the fraction of a second it carries, and a whole
// second without one, in both versions.
func TestDateTimesKeepTheFraction(t *testing.T) {
	setupDateTimes()
	for _, tc := range []struct{ in, want string }{
		{`"2026-01-01T10:00:00.123Z"`, `"2026-01-01T10:00:00.123Z"`},
		{`"2026-01-01T10:05:00.5Z"`, `"2026-01-01T10:05:00.5Z"`},
		{`"2026-01-01T10:00:00Z"`, `"2026-01-01T10:00:00Z"`},
		{`"2026-01-01T12:00:00.500+02:00"`, `"2026-01-01T10:00:00.5Z"`},
	} {
		var d16 types16.DateTime
		var d201 types201.DateTime
		if err := json.Unmarshal([]byte(tc.in), &d16); err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal([]byte(tc.in), &d201); err != nil {
			t.Fatal(err)
		}
		for _, d := range []json.Marshaler{&d16, &d201} {
			if got, err := d.MarshalJSON(); err != nil || string(got) != tc.want {
				t.Errorf("%s: got %s (%v), want %s", tc.in, got, err, tc.want)
			}
		}
	}
}
