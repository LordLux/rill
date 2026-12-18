import { describe, expect, test } from 'bun:test';

import { durationToSeconds, looksLikeDuration, scanBadges } from '../src/parser/text.ts';

describe('durationToSeconds / looksLikeDuration', () => {
  test.each([
    ['0:15', 15],
    ['10:02', 602],
    ['1:02:03', 3723],
    ['120:00:00', 432000],
    ['1000:00:00', 3600000],
    ['1,000,000:00:00', 3600000000],
    ['1.000.000:00:00', 3600000000],
    ['1\u00A0000:30:45', 3601845],
  ])('parses %s -> %d', (input, expected) => {
    expect(looksLikeDuration(input)).toBe(true);
    expect(durationToSeconds(input)).toBe(expected);
  });

  test.each(['New', '4K', 'LIVE', '1,000:00', '1:60', '12,34:00:00', ''])('rejects %s', (input) => {
    expect(looksLikeDuration(input)).toBe(false);
    expect(durationToSeconds(input)).toBeNull();
  });

  test('scanBadges classifies long formatted durations as duration, not a badge chip', () => {
    const scan = scanBadges({
      overlays: [
        { thumbnailBadgeViewModel: { text: '1,000,000:00:00' } },
      ],
      badges: [
        { metadataBadgeRenderer: { label: 'New' } },
      ],
    });
    expect(scan.durationSeconds).toBe(3600000000);
    expect(scan.labels).toEqual(['New']);
  });
});
