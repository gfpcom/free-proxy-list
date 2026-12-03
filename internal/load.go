package internal

import (
	"bufio"
	"bytes"
	"fmt"
	"log"
	"regexp"
	"strconv"
	"strings"
	"time"
)

func Load(proto string, content []byte) error {
	return load(proto, content, false)
}

func ValidateSource(proto string, content []byte) error {
	return load(proto, content, true)
}

func load(proto string, content []byte, validate bool) error {
	s := bufio.NewScanner(bytes.NewReader(content))
	var line, src string
	lineNumber := 0
	feedCount := 0
	var transformer Transformer
	var transformerOptions string
	var parser Parser
	for s.Scan() {
		lineNumber++
		line = strings.TrimSpace(s.Text())
		if line == "" {
			continue
		}

		if strings.HasPrefix(line, "https://") || strings.HasPrefix(line, "http://") {
			feedCount++
			transformerName := ""
			if items := strings.Split(line, ","); len(items) > 1 {
				transformerName, _ = parseTransformerSpec(strings.TrimSpace(items[1]))
			}
			var err error
			src, transformer, transformerOptions, parser, err = parseLine(line)
			if err != nil {
				if validate {
					return fmt.Errorf("line %d: invalid source configuration: %w", lineNumber, err)
				}
				log.Printf("line %d: invalid source configuration: %v", lineNumber, err)
				continue
			}
			if src == "" {
				if validate {
					return fmt.Errorf("line %d: invalid feed URL", lineNumber)
				}
				continue
			}
			if transformerName == "json" {
				if err := validateJSONTransformerOptions(transformerOptions); err != nil {
					return fmt.Errorf("line %d: invalid json transformer: %w", lineNumber, err)
				}
			}
			if transformerName == "singbox" {
				if err := validateSingBoxTransformerOptions(transformerOptions); err != nil {
					return fmt.Errorf("line %d: invalid singbox transformer: %w", lineNumber, err)
				}
			}

			var count int
			if transformerName == "curl" {
				count = FetchCurl(proto, src, transformerOptions, parser)
			} else {
				count = Fetch(proto, src, transformer, transformerOptions, parser)
			}
			log.Printf("> %v %s", count, src)
			if validate && count == 0 {
				return fmt.Errorf("line %d: feed %s produced no valid proxies", lineNumber, src)
			}
		} else if validate {
			return fmt.Errorf("line %d: expected an http(s) feed URL", lineNumber)
		}
	}

	if err := s.Err(); err != nil {
		return err
	}
	if validate && feedCount == 0 {
		return fmt.Errorf("no feed URLs found")
	}
	return nil
}

func roundToNearestIncrement(currentHour int, increment int) int {
	if increment <= 0 || increment > 24 {
		return currentHour
	}

	// Generate valid hours based on increment
	var validHours []int
	for h := 0; h < 24; h += increment {
		validHours = append(validHours, h)
	}

	closest := 0
	minDiff := 24

	for _, validHour := range validHours {
		diff := currentHour - validHour
		if diff < 0 {
			diff = -diff
		}
		if diff > 12 {
			diff = 24 - diff
		}

		if diff < minDiff {
			minDiff = diff
			closest = validHour
		}
	}

	return closest
}

func applyTokenizer(url string) string {
	now := time.Now()

	hour := now.Hour()
	minute := now.Minute()
	// Handle {HH/N} tokens with regex
	hhIncrementRegex := regexp.MustCompile(`\{HH/(\d+)\}`)
	url = hhIncrementRegex.ReplaceAllStringFunc(url, func(match string) string {
		incrementStr := hhIncrementRegex.FindStringSubmatch(match)[1]
		increment, err := strconv.Atoi(incrementStr)
		if err != nil {
			return match
		}
		roundedHour := roundToNearestIncrement(hour, increment)
		return fmt.Sprintf("%02d", roundedHour)
	})

	replacements := map[string]string{
		"{YYYY}": fmt.Sprintf("%04d", now.Year()),
		"{MM}":   fmt.Sprintf("%02d", now.Month()),
		"{DD}":   fmt.Sprintf("%02d", now.Day()),
		"{HH}":   fmt.Sprintf("%02d", hour),
		"{mm}":   fmt.Sprintf("%02d", minute),
		"{M}":    fmt.Sprintf("%d", now.Month()),
	}

	for token, val := range replacements {
		url = strings.ReplaceAll(url, token, val)
	}

	return url
}

func parseLine(line string) (string, Transformer, string, Parser, error) {

	if strings.HasPrefix(line, "https://") || strings.HasPrefix(line, "http://") {
		items := strings.Split(line, ",")

		var src string
		transformer := FromRaw
		transformerOptions := ""
		parser := ParseProxyURL

		if len(items) > 0 {
			src = applyTokenizer(strings.TrimSpace(items[0]))
		}

		if len(items) > 1 {
			transformer, transformerOptions = GetTransformer(strings.TrimSpace(items[1]))
		}

		if len(items) > 2 {
			var err error
			parser, err = GetParser(strings.TrimSpace(items[2]))
			if err != nil {
				return "", nil, "", nil, err
			}
		}

		return src, transformer, transformerOptions, parser, nil
	}

	return "", nil, "", nil, fmt.Errorf("expected an http(s) feed URL")
}
