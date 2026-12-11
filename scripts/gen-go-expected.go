// Command gen-go-expected runs Go's archive/tar reader over every archive in
// Tests/Conformance/go and writes the headers it reports to
// Tests/Conformance/go/expected.json. That file is the ground truth the Swift
// reader must match for the Go conformance archives.
//
// Each archive also records the Go test that covers it (go_test), found by
// scanning the pinned Go tree's archive/tar test files for the archive name and
// taking the nearest "func Test" above the reference.
//
// It is a generator, like scripts/gen-fixtures.py: it needs a Go toolchain and
// is not part of the build. Re-run it only to refresh expected.json from a new
// pinned Go commit.
package main

import (
	"archive/tar"
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

type header struct {
	Name          string            `json:"name"`
	Linkname      string            `json:"linkname,omitempty"`
	Mode          int64             `json:"mode"`
	Uid           int               `json:"uid"`
	Gid           int               `json:"gid"`
	ModTimeSec    int64             `json:"mod_time_sec"`
	ModTimeNan    int64             `json:"mod_time_nan,omitempty"`
	Typeflag      string            `json:"typeflag"`
	Size          int64             `json:"size"`
	Devmajor      int64             `json:"devmajor,omitempty"`
	Devminor      int64             `json:"devminor,omitempty"`
	Format        string            `json:"format"`
	PAXRecords    map[string]string `json:"pax_records,omitempty"`
	ContentSHA256 string            `json:"content_sha256,omitempty"`
}

type archive struct {
	GoTest  string   `json:"go_test"`
	Entries []header `json:"entries"`
	Error   string   `json:"error,omitempty"`
}

var testFuncRe = regexp.MustCompile(`^func (Test\w+)\(`)

func main() {
	dir := "Tests/Conformance/go"
	files, err := os.ReadDir(dir)
	if err != nil {
		fatal(err)
	}
	var names []string
	for _, f := range files {
		if f.IsDir() || !strings.HasSuffix(f.Name(), ".tar") {
			continue
		}
		names = append(names, f.Name())
	}
	sort.Strings(names)

	goroot := os.Getenv("GOROOT")
	if goroot == "" {
		goroot = goEnv("GOROOT")
	}
	testFiles := []string{
		filepath.Join(goroot, "src", "archive", "tar", "reader_test.go"),
		filepath.Join(goroot, "src", "archive", "tar", "writer_test.go"),
	}

	out := map[string]archive{}
	for _, name := range names {
		arc := readArchive(filepath.Join(dir, name))
		arc.GoTest = goTestFor(strings.TrimSuffix(name, ".tar"), testFiles)
		out[name] = arc
	}
	data, err := json.MarshalIndent(out, "", "  ")
	if err != nil {
		fatal(err)
	}
	data = append(data, '\n')
	if err := os.WriteFile(filepath.Join(dir, "expected.json"), data, 0o644); err != nil {
		fatal(err)
	}
	for _, name := range names {
		arc := out[name]
		if arc.Error != "" {
			fmt.Printf("%-28s %2d entries  %s  err: %s\n", name, len(arc.Entries), arc.GoTest, arc.Error)
		} else {
			fmt.Printf("%-28s %2d entries  %s\n", name, len(arc.Entries), arc.GoTest)
		}
	}
	fmt.Printf("--- %d archives, expected.json written\n", len(names))
}

// goTestFor returns the name of the Go test that references the archive with
// the given stem, or "?" if none of the test files mention it.
func goTestFor(stem string, testFiles []string) string {
	re := regexp.MustCompile(`testdata/` + regexp.QuoteMeta(stem) + `\.tar(\.base64|\.bz2)?`)
	for _, path := range testFiles {
		f, err := os.Open(path)
		if err != nil {
			continue
		}
		sc := bufio.NewScanner(f)
		sc.Buffer(make([]byte, 1024*1024), 1024*1024)
		var current, match string
		for sc.Scan() {
			if m := testFuncRe.FindStringSubmatch(sc.Text()); m != nil {
				current = m[1]
			}
			if match == "" && re.MatchString(sc.Text()) {
				match = current
			}
		}
		f.Close()
		if match != "" {
			return match
		}
	}
	return "?"
}

func goEnv(key string) string {
	out, err := execGo("env", key)
	if err != nil {
		fatal(fmt.Errorf("go env %s: %w", key, err))
	}
	return strings.TrimSpace(out)
}

func execGo(args ...string) (string, error) {
	cmd := exec.Command("go", args...)
	var sb strings.Builder
	cmd.Stdout = &sb
	cmd.Stderr = &sb
	if err := cmd.Run(); err != nil {
		return "", err
	}
	return sb.String(), nil
}

func readArchive(path string) archive {
	var arc archive
	f, err := os.Open(path)
	if err != nil {
		arc.Error = err.Error()
		return arc
	}
	defer f.Close()
	tr := tar.NewReader(f)
	for {
		hdr, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			arc.Error = err.Error()
			break
		}
		var contentSHA string
		if hdr.Size > 0 {
			h := sha256.New()
			if _, err := io.Copy(h, tr); err != nil {
				arc.Error = err.Error()
				break
			}
			contentSHA = hex.EncodeToString(h.Sum(nil))
		}
		arc.Entries = append(arc.Entries, header{
			Name:          hdr.Name,
			Linkname:      hdr.Linkname,
			Mode:          int64(hdr.Mode),
			Uid:           hdr.Uid,
			Gid:           hdr.Gid,
			ModTimeSec:    hdr.ModTime.Unix(),
			ModTimeNan:    int64(hdr.ModTime.Nanosecond()),
			Typeflag:      string(hdr.Typeflag),
			Size:          hdr.Size,
			Devmajor:      hdr.Devmajor,
			Devminor:      hdr.Devminor,
			Format:        hdr.Format.String(),
			PAXRecords:    hdr.PAXRecords,
			ContentSHA256: contentSHA,
		})
	}
	return arc
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "gen-go-expected:", err)
	os.Exit(1)
}
