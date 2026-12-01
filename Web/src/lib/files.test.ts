import { describe, expect, it } from 'vitest'
import { attachedFileName, fileBadge, fileSize } from './files'

describe('attached file chips', () => {
  it('labels a file by its type, size and last path part', () => {
    expect(fileBadge('Lease.PDF')).toBe('PDF')
    expect(fileBadge('notes')).toBe('FILE')
    expect(fileBadge('archive.tar.gzipped')).toBe('FILE')
    expect(fileSize(512)).toBe('512 B')
    expect(fileSize(830_000)).toBe('830 KB')
    expect(fileSize(1_240_000)).toBe('1.2 MB')
    expect(attachedFileName('project:docs/Lease 2026.pdf')).toBe('Lease 2026.pdf')
  })
})
