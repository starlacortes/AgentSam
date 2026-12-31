import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type ClipboardEvent, type DragEvent, type FormEvent, type KeyboardEvent } from 'react'
import { useDialogs } from '../components/ConfirmDialog'
import { SidebarSetup, type SetupStep } from '../components/coordinator/GettingStarted'
import { DigestLine, DigestModal, digestIsEmpty } from '../components/coordinator/ContextDigest'
import { currentSubscription, pushSupported } from '../lib/push'
import { Link, useLocation, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import { api, errorMessage, uploadPhoto, uploadProjectFile } from '../api/client'
import type { AgentActionRequest, ArchiveSettings, ConnectorStatus, ContextDigest as Digest, Conversation, ConversationSummary, GuideState, MissionDetail, ProviderStatus, BrowserView, ChoiceReply, AutomationView } from '../api/types'
import { useAuth } from '../auth/AuthContext'
import { AgentWorkroom } from '../components/coordinator/AgentWorkroom'
import { CoordinatorSidebar } from '../components/coordinator/CoordinatorSidebar'
import { ConversationMessages, stopReadAloud, type MessageHandlers } from '../components/coordinator/ConversationMessages'
import { SidePanel, type CanvasState } from '../components/coordinator/SidePanel'
import { PromptCardsModal } from '../components/coordinator/PromptCardsModal'
import { listPromptCards, type PromptCard } from '../lib/promptCards'
import { ArchivedChats, RetentionPrompt } from '../components/coordinator/ArchiveModals'
import { Guide } from '../components/coordinator/Guide'
import { Icon } from '../components/coordinator/Icon'
import { VoiceMode, type VoicePartial, type VoiceReply } from '../components/coordinator/VoiceMode'
import { PopMenu, type PopMenuItem } from '../components/coordinator/PopMenu'
import { BrowserWindow } from '../components/coordinator/BrowserWindow'
import { ErrorBanner, Spinner } from '../components/ui'
import { useI18n } from '../i18n'
import { useLiveChat, upsertMessage } from '../lib/liveChat'
import { canvasForFinishedFiles, chatTitle, connectorLabel, pollDelay, shouldPoll, workspaceFileSource, wroteFreshFiles, browserTimeZone } from '../lib/coordinator'
import { pickEntry } from '../lib/preview'
import { isPhotoFile, MAX_PHOTOS, preparePhoto, type PendingPhoto } from '../lib/photos'
import { fileBadge, fileSize, MAX_FILE_BYTES, MAX_FILES, type PendingFile } from '../lib/files'
import { finishShare, hasShares, markShareComposed, onShare, sharedFiles, takeShareOrigin, takeShares, withSharedText } from '../lib/appShare'
import { deviceKind } from '../lib/device'
import { transcribeConversation } from '../lib/voice'
import { useDocumentTitle } from '../lib/useDocumentTitle'

const DRAFT_PREFIX = 'agentsam.draft.'
const SETUP_HIDDEN_KEY = 'agentsam.setupHidden'
const CANVAS_WIDTH_KEY = 'agentsam.canvasWidth'
const BROWSER_AUTO_KEY = 'agentsam.browserAutoOpen'
const MAX_ATTACHMENT_BYTES = 200_000
const TEXT_ATTACHMENT = /\.(txt|md|markdown|csv|tsv|json|ya?ml|xml|html?|css|m?js|ts|tsx|jsx|py|rb|go|rs|swift|java|kt|c|h|cpp|sh|sql|log|toml|ini|env\.example)$/i

function readStored(key: string): string | null {
  try { return window.localStorage.getItem(key) } catch { return null }
}

function writeStored(key: string, value: string | null) {
  try {
    if (value) window.localStorage.setItem(key, value)
    else window.localStorage.removeItem(key)
  } catch { /* storage unavailable: drafts are a convenience only */ }
}

function clampCanvasWidth(width: number): number {
  return Math.round(Math.min(Math.max(width, 340), Math.max(340, window.innerWidth - 520)))
}

/** A dropped or pasted text file, as a fenced block the model can read. */
export function attachmentBlock(name: string, text: string): string {
  const ext = name.includes('.') ? name.split('.').pop()!.toLowerCase() : ''
  const fence = text.includes('```') ? '~~~~' : '```'
  return `${name}:\n${fence}${ext}\n${text.replace(/\s+$/, '')}\n${fence}\n`
}

function mergeConversation(list: ConversationSummary[], conversation: Conversation): ConversationSummary[] {
  const rest = list.filter((item) => item.id !== conversation.id)
  // An archived chat stays out of the sidebar even while it is open.
  if (conversation.archivedAt) return rest
  return [conversation, ...rest].sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))
}

export function CoordinatorPage() {
  const { id } = useParams()
  const navigate = useNavigate()
  const location = useLocation()
  const [searchParams, setSearchParams] = useSearchParams()
  const { t, lang } = useI18n()
  const { isAdmin } = useAuth()
  const dialogs = useDialogs()
  const [conversations, setConversations] = useState<ConversationSummary[]>([])
  const [conversation, setConversation] = useState<Conversation | null>(null)
  const [connectors, setConnectors] = useState<ConnectorStatus[]>([])
  const [providers, setProviders] = useState<ProviderStatus[]>([])
  const [guide, setGuide] = useState<GuideState | null>(null)
  const [draft, setDraft] = useState('')
  /** The project a not-yet-saved chat will start in ("New project" on another page passes it along). */
  const [projectName, setProjectName] = useState(() => (location.state as { project?: string } | null)?.project?.trim() || 'Personal')
  const [sidebarOpen, setSidebarOpen] = useState(false)
  const [voiceOpen, setVoiceOpen] = useState(false)
  /** How many automations run in this chat, for the header button. */
  const [automationCount, setAutomationCount] = useState(0)
  const [promptCards, setPromptCards] = useState<PromptCard[]>([])
  /** The prompt cards list, when open; `draft` is text waiting to be saved as a new card. */
  const [promptCardsOpen, setPromptCardsOpen] = useState<{ draft?: string } | null>(null)
  const [browserAvailable, setBrowserAvailable] = useState(false)
  const [browserOpen, setBrowserOpen] = useState(false)
  /** The reply Ada opened the browser for; while set, the window folds away by itself once she's done. */
  const [browserFor, setBrowserFor] = useState<string | null>(null)
  /** Phones: the browser fills the screen instead of sharing it with the chat. */
  const [browserFull, setBrowserFull] = useState(false)
  const [browserAutoOpen, setBrowserAutoOpen] = useState(() => readStored(BROWSER_AUTO_KEY) !== 'off')
  /** Replies whose browser use already opened the window (or found it closed by the person), so it opens once per reply. */
  const browserSeen = useRef(new Set<string>())
  const [archiveSettings, setArchiveSettings] = useState<ArchiveSettings | null>(null)
  const [retentionFor, setRetentionFor] = useState<string | null>(null)
  const [archivedOpen, setArchivedOpen] = useState(false)
  const [archivedNotice, setArchivedNotice] = useState<{ id: string; title: string } | null>(null)
  const [loading, setLoading] = useState(true)
  const [sending, setSending] = useState(false)
  const [actions, setActions] = useState<AgentActionRequest[]>([])
  const [error, setError] = useState<string | null>(null)
  const [canvas, setCanvas] = useState<CanvasState | null>(null)
  const [canvasWidth, setCanvasWidth] = useState(() => Number(readStored(CANVAS_WIDTH_KEY)) || 520)
  const [dragging, setDragging] = useState(false)
  const [photos, setPhotos] = useState<PendingPhoto[]>([])
  // Files picked for the next message. They stay in the composer as chips; the chat stays put.
  const [pendingFiles, setPendingFiles] = useState<PendingFile[]>([])
  const filesRef = useRef<PendingFile[]>([])
  const [preparing, setPreparing] = useState(0)
  const input = useRef<HTMLTextAreaElement>(null)
  const uploadInput = useRef<HTMLInputElement>(null)
  const cameraInput = useRef<HTMLInputElement>(null)
  const libraryInput = useRef<HTMLInputElement>(null)
  const photosRef = useRef<PendingPhoto[]>([])
  // On phones the photo button offers the camera or the library; elsewhere it opens the file picker.
  const touch = useMemo(() => typeof window.matchMedia === 'function' && window.matchMedia('(pointer: coarse)').matches, [])
  const draftKey = useRef<string>(`${DRAFT_PREFIX}new`)
  const carryDraft = useRef(false)
  const sendLock = useRef(false)
  const mounted = useRef(true)
  const running = shouldPoll(conversation)
  const hasProvider = providers.some((provider) => provider.hasKey)
  // Getting started: three steps folded into the sidebar, until they are done or the person hides them.
  const [alertsOn, setAlertsOn] = useState<boolean | null>(null)
  const [setupHidden, setSetupHidden] = useState(() => readStored(SETUP_HIDDEN_KEY) === 'yes')
  useEffect(() => {
    if (!pushSupported()) return
    void currentSubscription().then((subscription) => setAlertsOn(Boolean(subscription))).catch(() => setAlertsOn(false))
  }, [])
  const setupSteps: SetupStep[] = [
    { id: 'key', done: hasProvider, to: isAdmin ? '/settings/providers' : undefined },
    { id: 'service', done: connectors.some((connector) => connector.configured), to: '/settings/connections' },
    ...(alertsOn === null ? [] : [{ id: 'alerts' as const, done: alertsOn, to: '/settings/permissions' }]),
  ]
  const emptyChat = !conversation || (conversation.messages.length === 0 && actions.length === 0)
  const showSetup = !loading && !setupHidden && setupSteps.some((step) => !step.done)
  const hideSetup = () => { setSetupHidden(true); writeStored(SETUP_HIDDEN_KEY, 'yes') }
  // Where we left off: fetched fresh each time a new chat opens, the same digest Ada starts it with.
  const [digest, setDigest] = useState<Digest | null>(null)
  const [digestOpen, setDigestOpen] = useState(false)
  useEffect(() => {
    if (!emptyChat) return
    let live = true
    void api<Digest>('workspace/digest').then((value) => { if (live) setDigest(value) }).catch(() => { if (live) setDigest(null) })
    return () => { live = false }
  }, [emptyChat, conversation?.id])
  const gmail = connectors.find((connector) => connector.id === 'gmail')
  useDocumentTitle(conversation ? chatTitle(conversation.title, t) : t('Chat'))
  // What Ada is doing right now (e.g. "Searching Gmail"), for the status box under the voice orb.
  const liveActivity = useMemo(() => {
    const reply = [...(conversation?.messages ?? [])].reverse().find((message) => message.status === 'running')
    if (!reply) return null
    return [...(reply.steps ?? [])].reverse().find((step) => step.state === 'working')?.label
      ?? reply.activity.find((item) => item.agentName === 'Ada' && item.state === 'working')?.summary
      ?? null
  }, [conversation?.messages])
  // The reply that is using Ada's browser right now, if any.
  const browserReply = useMemo(() => [...(conversation?.messages ?? [])].reverse().find((message) => message.role === 'assistant' && message.status === 'running' && message.usedBrowser)?.id ?? null, [conversation?.messages])
  const missionIDs = useMemo(() => [...new Set([...(conversation?.messages ?? [])].reverse().flatMap((message) => message.missionIDs))], [conversation?.messages])

  // Per-conversation drafts survive reloads and switching chats.
  useEffect(() => {
    const key = `${DRAFT_PREFIX}${id ?? 'new'}`
    if (key === draftKey.current) return
    draftKey.current = key
    if (carryDraft.current) { carryDraft.current = false; return }
    setDraft(readStored(key) ?? '')
  }, [id])
  useEffect(() => { writeStored(draftKey.current, draft) }, [draft])
  // Ada's browser is offered to admins, and only when the server has one.
  useEffect(() => {
    if (!isAdmin) return
    void api<BrowserView>('browser').then((view) => setBrowserAvailable(view.available)).catch(() => setBrowserAvailable(false))
  }, [isAdmin])

  // When Ada starts using her browser, its live window opens beside the chat by itself, once per reply.
  useEffect(() => {
    if (!browserReply || !browserAvailable || browserSeen.current.has(browserReply)) return
    browserSeen.current.add(browserReply)
    if (!browserAutoOpen || browserOpen) return
    setBrowserFor(browserReply)
    setBrowserOpen(true)
  }, [browserReply, browserAvailable, browserAutoOpen, browserOpen])
  // Ada is done with the window once that reply has finished and no browser approval is waiting on the person.
  const browserDone = Boolean(browserFor) && browserReply !== browserFor
    && !conversation?.messages.some((message) => message.id === browserFor && message.status === 'running')
    && !actions.some((action) => action.kind === 'browser' && action.status === 'pending')
  const openBrowser = () => { setBrowserFor(null); setBrowserOpen(true) }
  const closeBrowser = useCallback(() => { setBrowserOpen(false); setBrowserFor(null); setBrowserFull(false) }, [])
  const chooseBrowserAutoOpen = (on: boolean) => { setBrowserAutoOpen(on); writeStored(BROWSER_AUTO_KEY, on ? null : 'off') }

  // A new chat starts with a fresh panel, kept open if it was.
  useEffect(() => { setCanvas((current) => current ? { tab: current.tab, source: null, missionID: null } : null) }, [id])

  // When Ada finishes a reply that wrote files, the sidebar opens them by itself — a page she
  // wrote goes straight to the preview tab. It fires once per message, and only for replies
  // this page watched go from running to complete (never for history loaded on open).
  const autoOpened = useRef<string>('')
  const observedWorking = useRef<string | null>(null)
  useEffect(() => {
    const running = [...(conversation?.messages ?? [])].reverse().find((message) => message.status === 'running')
    if (running) observedWorking.current = running.id
  }, [conversation?.messages])
  useEffect(() => {
    const conversationID = conversation?.id
    const target = conversation?.messages.find((message) => message.id === observedWorking.current)
    if (!conversationID || !target || target.status !== 'complete') return
    observedWorking.current = null
    if (autoOpened.current === target.id) return
    if (wroteFreshFiles(target)) {
      const next = canvasForFinishedFiles(target.fileIDs, target)
      if (!next) return
      autoOpened.current = target.id
      setCanvas((current) => current && current.source ? current : ({
        tab: next.tab,
        source: workspaceFileSource(conversationID, target.fileIDs),
        missionID: null,
      }))
      return
    }
    // A finished run (solo or a team) that produced a page opens it in the preview too.
    const missionID = target.missionIDs[0]
    if (!missionID) return
    let active = true
    void api<MissionDetail>(`missions/${missionID}`).then((detail) => {
      const entry = pickEntry(detail.deliverables)
      if (!active || !entry) return
      autoOpened.current = target.id
      setCanvas((current) => current && current.source ? current : ({
        tab: 'preview',
        source: { kind: 'mission', missionID, entry },
        missionID,
      }))
    }).catch(() => {})
    return () => { active = false }
  }, [conversation?.messages, conversation?.id])
  // Reset the once-per-message guard when switching conversations.
  useEffect(() => { autoOpened.current = ''; observedWorking.current = null }, [id])
  // The header shows a button when automations run in this chat; Ada may add one during a reply.
  const chatRunning = conversation?.messages.some((message) => message.status === 'running') ?? false
  useEffect(() => {
    if (!id) { setAutomationCount(0); return }
    void api<AutomationView[]>(`automations?chat=${id}`).then((list) => setAutomationCount(list.length)).catch(() => setAutomationCount(0))
  }, [id, chatRunning])

  useLayoutEffect(() => {
    const element = input.current
    if (!element) return
    element.style.height = 'auto'
    element.style.height = `${Math.min(element.scrollHeight, 220)}px`
  }, [draft])

  const replaceConversation = useCallback((next: Conversation) => {
    setConversation((current) => current?.id === next.id && current.updatedAt > next.updatedAt ? current : next)
    setConversations((current) => mergeConversation(current, next))
  }, [])

  const refreshWorkspace = useCallback(async () => {
    const chats = await api<ConversationSummary[]>('conversations')
    if (!mounted.current) return
    setConversations(chats)
  }, [])

  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  useEffect(() => { photosRef.current = photos }, [photos])
  // Thumbnails are object URLs; free them when the page goes away.
  useEffect(() => () => { for (const photo of photosRef.current) URL.revokeObjectURL(photo.url) }, [])

  useEffect(() => {
    let active = true
    void (async () => {
      try {
        const [chats, connectionList, providerList, guideState] = await Promise.all([
          api<ConversationSummary[]>('conversations'),
          api<ConnectorStatus[]>('connectors'),
          api<ProviderStatus[]>('providers'),
          api<GuideState>('workspace/guide'),
        ])
        if (!active) return
        setConversations(chats)
        setConnectors(connectionList)
        setProviders(providerList)
        setGuide(guideState)
      } catch (err) {
        if (active) setError(errorMessage(err))
      } finally {
        if (active) setLoading(false)
      }
    })()
    return () => { active = false }
  }, [])

  useEffect(() => {
    if (!id) {
      setConversation(null)
      return
    }
    let active = true
    void api<Conversation>(`conversations/${id}`).then((result) => {
      if (active) replaceConversation(result)
    }).catch((err) => {
      if (active) setError(errorMessage(err))
    })
    return () => { active = false }
  }, [id, replaceConversation])

  useEffect(() => {
    setActions([])
    if (!id) return
    let active = true
    void api<AgentActionRequest[]>(`conversations/${id}/actions`).then((result) => { if (active) setActions(result) }).catch((err) => { if (active) setError(errorMessage(err)) })
    return () => { active = false }
  }, [id])

  // Live updates: while a reply runs, the server streams it; polling below only runs while the stream is not connected.
  const conversationRef = useRef<Conversation | null>(null)
  conversationRef.current = conversation
  const live = useLiveChat(conversation?.id ?? null, running, {
    onSnapshot: (next) => { if (mounted.current) replaceConversation(next) },
    onMessage: (message) => {
      if (!mounted.current) return
      setConversation((current) => current ? upsertMessage(current, message) : current)
    },
    onActions: () => {
      const currentID = conversationRef.current?.id
      if (currentID) void api<AgentActionRequest[]>(`conversations/${currentID}/actions`).then((result) => { if (mounted.current) setActions(result) }).catch(() => undefined)
    },
    onDone: (message) => {
      const currentID = conversationRef.current?.id
      if (!currentID) return
      if (message && mounted.current) setConversation((current) => current ? upsertMessage(current, message) : current)
      // The finished chat, once, for what the reply left behind (files, title) and the sidebar.
      void api<Conversation>(`conversations/${currentID}`).then((result) => {
        if (!mounted.current) return
        replaceConversation(result)
        void refreshWorkspace().catch((err) => setError(errorMessage(err)))
        void api<AgentActionRequest[]>(`conversations/${currentID}/actions`).then(setActions).catch(() => undefined)
      }).catch((err) => { if (mounted.current) setError(errorMessage(err)) })
    },
  })

  const liveRef = useRef(false)
  liveRef.current = live

  useEffect(() => {
    const currentID = conversation?.id
    if (live) return
    if (!currentID || (!running && !actions.some((action) => ['pending', 'approved', 'executing'].includes(action.status)))) return
    const timer = window.setTimeout(() => {
      void api<AgentActionRequest[]>(`conversations/${currentID}/actions`).then(setActions).catch((err) => { if (mounted.current) setError(errorMessage(err)) })
    }, 900)
    return () => window.clearTimeout(timer)
  }, [conversation?.id, running, actions, live])

  useEffect(() => {
    if (live || !running || !conversation || !shouldPoll(conversation)) return
    const currentID = conversation.id
    const timer = window.setTimeout(() => {
      void api<Conversation>(`conversations/${currentID}`).then((result) => {
        if (!mounted.current) return
        replaceConversation(result)
        if (!shouldPoll(result)) void refreshWorkspace().catch((err) => setError(errorMessage(err)))
      }).catch((err) => {
        if (mounted.current) setError(errorMessage(err))
      })
    }, pollDelay(conversation))
    return () => window.clearTimeout(timer)
  }, [conversation, running, live, replaceConversation, refreshWorkspace])

  useEffect(() => {
    const shortcut = (event: globalThis.KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
        event.preventDefault()
        setSidebarOpen(true)
        window.setTimeout(() => document.getElementById('co-chat-search')?.focus(), 0)
      }
    }
    window.addEventListener('keydown', shortcut)
    return () => window.removeEventListener('keydown', shortcut)
  }, [])

  const stopRef = useRef<() => void>(() => {})
  useEffect(() => {
    const escape = (event: globalThis.KeyboardEvent) => {
      if (event.key !== 'Escape' || !running || voiceOpen) return
      // Escape typed into Ada's browser belongs to the page there, not to the chat.
      if (event.target instanceof Element && event.target.closest('.co-browser-dock')) return
      event.preventDefault()
      stopRef.current()
    }
    window.addEventListener('keydown', escape)
    return () => window.removeEventListener('keydown', escape)
  }, [running, voiceOpen])

  // A new chat is only saved once its first message is sent, so empty chats never pile up in the list.
  const newChat = (project?: string) => {
    setError(null)
    setProjectName(project ?? 'Personal')
    setDraft('')
    navigate('/')
    input.current?.focus()
  }

  const ensureConversation = async (): Promise<Conversation> => {
    if (conversation) return conversation
    const current = await api<Conversation>('conversations', { method: 'POST', body: { projectName } })
    replaceConversation(current)
    carryDraft.current = true
    writeStored(draftKey.current, null)
    navigate(`/chats/${current.id}`, { replace: true })
    return current
  }

  const transcribeVoice = async (audio: Blob): Promise<string> => {
    const current = await ensureConversation()
    return transcribeConversation(current.id, audio, lang)
  }

  const sendMessage = async (raw: string, waitForCompletion = false, onPartial?: (update: VoicePartial) => void, includePhotos = false, choice?: ChoiceReply): Promise<VoiceReply | null> => {
    const text = raw.trim()
    // The composer and voice mode send the photos waiting in the composer; quick replies and retries don't.
    const attached = includePhotos ? photosRef.current : []
    const attachedFiles = includePhotos ? filesRef.current.filter((file) => file.status !== 'error') : []
    if ((!text && !attached.length && !attachedFiles.length) || sendLock.current || (conversation && shouldPoll(conversation))) return null
    if (attachedFiles.some((file) => file.status === 'uploading')) return null
    sendLock.current = true
    setSending(true)
    setError(null)
    try {
      const current = await ensureConversation()
      const photoIDs: string[] = []
      for (const photo of attached) photoIDs.push((await uploadPhoto(current.id, photo.blob)).id)
      // Files picked before the chat was saved upload now; a failed one stops the send and shows its error.
      const fileIDs: string[] = []
      for (const file of attachedFiles) {
        const id = file.id ?? (await uploadPendingFile(current.id, file))
        if (!id) return null
        fileIDs.push(id)
      }
      const origin = takeShareOrigin()
      const body = { text, language: lang, timeZone: browserTimeZone(), device: deviceKind(), ...(origin ? { origin } : {}), ...(photoIDs.length ? { photoIDs } : {}), ...(fileIDs.length ? { fileIDs } : {}), ...(waitForCompletion ? { spoken: true } : {}), ...(choice ? { choice } : {}) }
      const result = await api<Conversation>(`conversations/${current.id}/messages`, { method: 'POST', body })
      if (!mounted.current) return null
      replaceConversation(result)
      if (!choice) setDraft('')
      if (attached.length) {
        for (const photo of attached) URL.revokeObjectURL(photo.url)
        setPhotos((list) => list.filter((photo) => !attached.includes(photo)))
      }
      if (attachedFiles.length) {
        const sent = new Set(attachedFiles.map((file) => file.key))
        setFileList(filesRef.current.filter((file) => !sent.has(file.key)))
      }
      if (!waitForCompletion) return null
      for (let attempt = 0; attempt < 700; attempt += 1) {
        await new Promise((resolve) => window.setTimeout(resolve, attempt === 0 ? 150 : 200))
        if (!mounted.current) return null
        // While the live stream is connected the chat on screen is current, so read it instead of fetching.
        const shown = liveRef.current && conversationRef.current?.id === current.id ? conversationRef.current : null
        const next = shown ?? await api<Conversation>(`conversations/${current.id}`)
        if (!shown) replaceConversation(next)
        const answer = next.messages.at(-1)
        if (answer && answer.role === 'assistant' && onPartial) {
          onPartial({ text: answer.text, speech: answer.speech, ack: answer.acknowledgement, final: answer.status === 'complete', speechPath: `/api/conversations/${current.id}/speech?lang=${lang}` })
        }
        if (answer && answer.status !== 'running') {
          void refreshWorkspace()
          return answer.status === 'complete' ? { text: answer.text, speechURL: `/api/conversations/${current.id}/messages/${answer.id}/speech?lang=${lang}&chunk=0` } : null
        }
      }
      setError(t('This response is taking longer than expected. Keep the chat open, or return to it later.'))
      return null
    } catch (err) {
      if (mounted.current) setError(errorMessage(err))
      return null
    } finally {
      sendLock.current = false
      if (mounted.current) setSending(false)
    }
  }

  const submit = (event: FormEvent) => {
    event.preventDefault()
    if (!preparing) void sendMessage(draft, false, undefined, true)
  }

  const composeKey = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (event.key === 'Enter' && !event.shiftKey && !event.nativeEvent.isComposing) {
      event.preventDefault()
      if (!preparing) void sendMessage(draft, false, undefined, true)
    }
    if (event.key === 'ArrowUp' && !draft && !event.shiftKey) {
      const last = [...(conversation?.messages ?? [])].reverse().find((message) => message.role === 'user')
      if (last) { event.preventDefault(); prompt(last.text) }
    }
  }

  const setFileList = (next: PendingFile[]) => {
    filesRef.current = next
    setPendingFiles(next)
  }
  const patchFile = (key: string, change: Partial<PendingFile>) => {
    if (!mounted.current) return
    setFileList(filesRef.current.map((file) => file.key === key ? { ...file, ...change } : file))
  }

  /** Uploads one picked file into the project; returns its `project:<path>`, or null after marking it failed. */
  const uploadPendingFile = async (conversationID: string, pending: PendingFile): Promise<string | null> => {
    if (!pending.file) return pending.id ?? null
    patchFile(pending.key, { status: 'uploading', error: undefined })
    try {
      const result = await uploadProjectFile(conversationID, pending.file, pending.name)
      patchFile(pending.key, { status: 'ready', id: result.path, file: undefined })
      return result.path
    } catch (err) {
      patchFile(pending.key, { status: 'error', error: errorMessage(err) })
      return null
    }
  }

  // Picked files become chips in the composer and go with the next message. Ada sees their names;
  // the files themselves land in the project files. The chat stays where it is.
  const upload = async (files: File[]) => {
    if (!files.length) return
    setError(null)
    const room = MAX_FILES - filesRef.current.length
    if (files.length > room) setError(t('You can attach up to {count} files to a message.', { count: MAX_FILES }))
    const added: PendingFile[] = files.slice(0, Math.max(0, room)).map((file) => {
      const key = `${Date.now()}-${Math.random().toString(36).slice(2)}`
      if (!file.size || file.size > MAX_FILE_BYTES) return { key, name: file.name, bytes: file.size, status: 'error', error: file.size ? t('Larger than 5 MB') : t('Empty file') }
      return { key, name: file.name, bytes: file.size, status: conversation ? 'uploading' : 'waiting', file }
    })
    if (!added.length) return
    setFileList([...filesRef.current, ...added])
    // In a chat that isn't saved yet, the files wait and upload with the first message.
    if (!conversation) return
    for (const pending of added) if (pending.status === 'uploading') await uploadPendingFile(conversation.id, pending)
  }

  const removeFile = (key: string) => setFileList(filesRef.current.filter((file) => file.key !== key))
  const retryFile = (key: string) => {
    const pending = filesRef.current.find((file) => file.key === key)
    if (!pending?.file) return
    if (conversation) void uploadPendingFile(conversation.id, pending)
    else patchFile(key, { status: 'waiting', error: undefined })
  }

  const addPhotos = async (files: File[]) => {
    const images = files.filter(isPhotoFile)
    if (!images.length) return
    const room = MAX_PHOTOS - photosRef.current.length
    if (images.length > room) setError(t('You can attach up to {count} photos to a message.', { count: MAX_PHOTOS }))
    const chosen = images.slice(0, Math.max(0, room))
    setPreparing((count) => count + chosen.length)
    for (const file of chosen) {
      try {
        const photo = await preparePhoto(file)
        if (!mounted.current || photosRef.current.length >= MAX_PHOTOS) { URL.revokeObjectURL(photo.url); continue }
        photosRef.current = [...photosRef.current, photo]
        setPhotos(photosRef.current)
      } catch {
        setError(t('{name} couldn’t be opened as a photo. Try a JPEG or PNG.', { name: file.name || t('That photo') }))
      } finally {
        if (mounted.current) setPreparing((count) => count - 1)
      }
    }
  }

  const removePhoto = (key: string) => {
    const photo = photosRef.current.find((item) => item.key === key)
    if (photo) URL.revokeObjectURL(photo.url)
    photosRef.current = photosRef.current.filter((item) => item.key !== key)
    setPhotos(photosRef.current)
  }

  const choosePhotos = (files: FileList | null) => {
    const list = [...(files ?? [])]
    if (list.length) void addPhotos(list)
  }

  const attach = async (files: FileList | File[]) => {
    const all = [...files]
    if (!all.length) return false
    // Photos become image attachments; text files are pasted into the message as before.
    void addPhotos(all.filter(isPhotoFile))
    const list = all.filter((file) => !isPhotoFile(file))
    const blocks: string[] = []
    const uploads: File[] = []
    for (const file of list.slice(0, 5)) {
      // Other documents (a PDF, a spreadsheet) and big text files are attached as files instead.
      if (!(file.type.startsWith('text/') || file.type === 'application/json' || TEXT_ATTACHMENT.test(file.name)) || file.size > MAX_ATTACHMENT_BYTES) { uploads.push(file); continue }
      blocks.push(attachmentBlock(file.name, await file.text()))
    }
    if (blocks.length) {
      setDraft((current) => `${current}${current && !current.endsWith('\n') ? '\n\n' : ''}${blocks.join('\n')}`.slice(0, 20000))
      input.current?.focus()
    }
    if (uploads.length) void upload(uploads)
    return true
  }

  // Shared from another iPhone app: once the new chat is on screen, the files go into the composer the same way
  // as a drop (photos as photos, documents as chips) and the text into the message box. Nothing is sent.
  const [shareArrivals, setShareArrivals] = useState(0)
  useEffect(() => onShare(() => setShareArrivals((count) => count + 1)), [])
  useEffect(() => {
    if (id || conversation || !hasShares()) return
    for (const item of takeShares()) {
      const files = sharedFiles(item)
      if (files.length) void attach(files)
      if (item.text) setDraft((current) => withSharedText(current, item.text))
      markShareComposed()
      finishShare(item.id)
    }
    window.setTimeout(() => input.current?.focus(), 0)
    // `attach` is rebuilt every render; this runs when a share arrives or the new chat is ready.
  }, [id, conversation, shareArrivals])

  const drop = (event: DragEvent<HTMLFormElement>) => {
    event.preventDefault()
    setDragging(false)
    if (!running) void attach(event.dataTransfer.files)
  }

  const paste = (event: ClipboardEvent<HTMLTextAreaElement>) => {
    if (!event.clipboardData.files.length) return
    event.preventDefault()
    void attach(event.clipboardData.files)
  }

  // Opening the preview by hand puts it in front: Ada's browser closes to make room.
  const openCanvas = useCallback((next: Partial<CanvasState>) => {
    closeBrowser()
    setCanvas((current) => ({
      tab: next.tab ?? current?.tab ?? 'preview',
      source: 'source' in next ? next.source ?? null : current?.source ?? null,
      missionID: 'missionID' in next ? next.missionID ?? null : current?.missionID ?? null,
    }))
  }, [closeBrowser])

  const resizeCanvas = useCallback((width: number) => {
    const next = clampCanvasWidth(width)
    setCanvasWidth(next)
    writeStored(CANVAS_WIDTH_KEY, String(next))
  }, [])

  useEffect(() => {
    let active = true
    void listPromptCards().then((cards) => { if (active) setPromptCards(cards) }).catch(() => {})
    return () => { active = false }
  }, [])

  const prompt = (text: string) => {
    setDraft(text)
    window.setTimeout(() => {
      input.current?.focus()
      input.current?.setSelectionRange(text.length, text.length)
    }, 0)
  }

  const stop = async () => {
    if (!conversation || !running) return
    try {
      await api(`conversations/${conversation.id}/stop`, { method: 'POST' })
      await new Promise((resolve) => window.setTimeout(resolve, 250))
      replaceConversation(await api<Conversation>(`conversations/${conversation.id}`))
    } catch (err) { setError(errorMessage(err)) }
  }

  const remove = async () => {
    if (!conversation || !(await dialogs.confirm({ title: t('Delete this conversation?'), detail: t('Its messages will be removed; jobs and files stay intact.'), confirm: t('Delete'), danger: true }))) return
    try {
      await api(`conversations/${conversation.id}`, { method: 'DELETE' })
      setConversations((current) => current.filter((item) => item.id !== conversation.id))
      setConversation(null)
      navigate('/')
    } catch (err) { setError(errorMessage(err)) }
  }

  // Archive: the first time, ask how long archives are kept; then archive straight away.
  const archiveNow = async (chatID: string) => {
    try {
      const archived = await api<Conversation>(`conversations/${chatID}/archive`, { method: 'POST' })
      setConversations((current) => current.filter((item) => item.id !== chatID))
      setArchivedNotice({ id: chatID, title: archived.title })
      if (conversation?.id === chatID) {
        setConversation(null)
        navigate('/')
      }
    } catch (err) { setError(errorMessage(err)) }
  }

  const archiveChat = async (chatID: string) => {
    try {
      const settings = archiveSettings ?? await api<ArchiveSettings>('workspace/archive')
      setArchiveSettings(settings)
      if (settings.configured) await archiveNow(chatID)
      else setRetentionFor(chatID)
    } catch (err) { setError(errorMessage(err)) }
  }

  const restored = (chat: Conversation) => {
    setConversations((current) => mergeConversation(current, chat))
    setConversation((current) => current?.id === chat.id ? chat : current)
  }

  const undoArchive = async () => {
    const notice = archivedNotice
    if (!notice) return
    setArchivedNotice(null)
    try { restored(await api<Conversation>(`conversations/${notice.id}/archive`, { method: 'DELETE' })) } catch (err) { setError(errorMessage(err)) }
  }

  // The undo offer fades after a few seconds.
  useEffect(() => {
    if (!archivedNotice) return
    const timer = window.setTimeout(() => setArchivedNotice(null), 6000)
    return () => window.clearTimeout(timer)
  }, [archivedNotice])

  const finishGuide = async () => {
    const state = await api<GuideState>('workspace/guide', { method: 'PATCH', body: { completed: true } })
    setGuide(state)
    if (searchParams.has('guide')) setSearchParams({}, { replace: true })
  }

  const restartGuide = async () => {
    const state = await api<GuideState>('workspace/guide', { method: 'PATCH', body: { completed: false } })
    setGuide(state)
    setSearchParams({ guide: '1' })
  }

  const updateProposal = (next: Conversation) => {
    replaceConversation(next)
    void refreshWorkspace().catch((err) => setError(errorMessage(err)))
  }

  stopRef.current = () => { void stop() }

  const handlers: MessageHandlers = {
    onUpdated: updateProposal,
    onRetry: (text) => void sendMessage(text),
    onEdit: prompt,
    onQuickReply: (text) => void sendMessage(text),
    onChoice: (reply, text) => void sendMessage(text, false, undefined, false, reply),
    onOpenCanvas: openCanvas,
    onStarter: prompt,
    onPromptCards: (draft) => setPromptCardsOpen({ draft }),
  }

  function showArchived() {
    setArchivedOpen(true)
    if (!archiveSettings) void api<ArchiveSettings>('workspace/archive').then(setArchiveSettings).catch(() => {})
  }
  // Other pages link here with ?archived=1 to open the archived chats list.
  useEffect(() => {
    if (searchParams.get('archived') !== '1') return
    showArchived()
    setSearchParams({}, { replace: true })
  })

  // Less-used chat actions sit behind one "more" button so the header stays calm.
  const chatMenu: PopMenuItem[] = [
    ...(conversation ? [{ label: t('Automate this chat'), icon: 'refresh' as const, onSelect: () => navigate(`/automations?new=1&chat=${conversation.id}`) }] : []),
    { label: t('Connections'), icon: 'plug', note: t(connectorLabel(gmail)), onSelect: () => navigate('/settings/connections') },
    { label: t('Open the guide'), icon: 'info', onSelect: () => void restartGuide().catch((err) => setError(errorMessage(err))) },
    ...(conversation ? [{ label: t('Delete conversation'), icon: 'trash' as const, danger: true, disabled: running, onSelect: () => void remove() }] : []),
  ]
  // One "+" for everything you can add: photos (camera on phones) and files for the project.
  const photosFull = running || photos.length + preparing >= MAX_PHOTOS
  const filesBusy = pendingFiles.some((file) => file.status === 'uploading')
  const sendableFiles = pendingFiles.some((file) => file.status !== 'error')
  const addMenu: PopMenuItem[] = [
    ...(touch ? [{ label: t('Take a photo'), icon: 'camera' as const, disabled: photosFull, onSelect: () => cameraInput.current?.click() }] : []),
    { label: touch ? t('Photo library') : t('Add photos'), icon: 'image', disabled: photosFull, onSelect: () => libraryInput.current?.click() },
    { label: t('Attach files'), icon: 'file', disabled: running || pendingFiles.length >= MAX_FILES, onSelect: () => uploadInput.current?.click() },
    { label: t('Prompt cards'), icon: 'spark', note: promptCards.length ? String(promptCards.length) : undefined, onSelect: () => setPromptCardsOpen({}) },
  ]

  // While Ada's browser is open it is the main area, with the chat beside it; the preview panel waits behind it.
  const showCanvas = canvas && !browserOpen
  return <div className={`co-app ${showCanvas ? 'with-canvas' : ''} ${browserOpen ? 'with-browser' : ''} ${browserOpen && browserFull ? 'browser-full' : ''}`} style={showCanvas ? { ['--co-canvas-width' as string]: `${clampCanvasWidth(canvasWidth)}px` } : undefined}>
    <CoordinatorSidebar conversations={conversations} selectedID={conversation?.id ?? null} open={sidebarOpen} onClose={() => setSidebarOpen(false)} onSelect={(chatID) => navigate(`/chats/${chatID}`)} onNew={newChat} pendingProject={conversation ? null : projectName} onArchive={(chatID) => void archiveChat(chatID)} onShowArchived={showArchived} archivedNotice={archivedNotice} onUndoArchive={() => void undoArchive()} setup={showSetup ? <SidebarSetup steps={setupSteps} onDismiss={hideSetup} onNavigate={() => setSidebarOpen(false)} /> : null} />
    <main className="co-main">
      <header className="co-chat-header">
        <button className="co-icon-button co-menu-button" aria-label={t('Open workspace sidebar')} onClick={() => setSidebarOpen(true)}><Icon name="menu" /></button>
        <div className="co-chat-heading"><span>{t(conversation?.projectName ?? projectName)} <span className="co-path-separator">/</span></span><h1>{chatTitle(conversation?.title, t)}</h1></div>
        <div className="co-header-actions">
          {conversation?.archivedAt ? <button className="co-archived-pill" title={t('Restore this chat to the sidebar')} onClick={() => void api<Conversation>(`conversations/${conversation.id}/archive`, { method: 'DELETE' }).then(restored).catch((err) => setError(errorMessage(err)))}><Icon name="archive" size={13} /><span>{t('Archived')}</span><b>{t('Restore')}</b></button> : null}
          {conversation && automationCount ? <button className="co-icon-button co-schedule-toggle active" aria-label={t('Automations run in this chat — open them')} title={t('Automations')} onClick={() => navigate(`/automations?chat=${conversation.id}`)}><Icon name="refresh" size={16} /></button> : null}
          {browserAvailable ? <button className={`co-icon-button co-browser-toggle ${browserOpen ? 'active' : ''}`} aria-label={browserOpen ? t('Hide Ada’s browser') : t('Show Ada’s browser')} aria-pressed={browserOpen} title={t('Ada’s browser')} onClick={() => browserOpen ? closeBrowser() : openBrowser()}><Icon name="monitor" size={16} />{browserReply && !browserOpen ? <i className="co-browser-live-dot" aria-hidden="true" /> : null}</button> : null}
          <button className={`co-icon-button co-canvas-toggle ${showCanvas ? 'active' : ''}`} aria-label={showCanvas ? t('Hide preview and console') : t('Show preview and console')} aria-pressed={Boolean(showCanvas)} title={t('Preview & console')} onClick={() => { if (showCanvas) { setCanvas(null); return } openCanvas({ tab: missionIDs.length ? 'console' : 'preview' }) }}><Icon name="panel" size={16} /></button>
          <button className="co-voice-button" onClick={() => { stopReadAloud(); setVoiceOpen(true) }} disabled={sending}><Icon name="mic" size={15} /><span>{t('Voice')}</span></button>
          <PopMenu label={t('More chat options')} icon="more" className="co-chat-menu" items={chatMenu} />
        </div>
      </header>
      <AgentWorkroom conversation={conversation} />
      <div className="co-chat-body">
        {loading && id ? <div className="co-loading"><Spinner /></div> : <ConversationMessages conversation={conversation} busy={sending || running} handlers={handlers} actions={actions} onActions={setActions} digest={!loading && digest && !digestIsEmpty(digest) ? <DigestLine digest={digest} onStarter={handlers.onStarter} onOpen={() => setDigestOpen(true)} /> : null} />}
      </div>
      <div className="co-composer-wrap">
        {!hasProvider && !loading ? <div className="co-provider-notice"><Icon name="info" size={16} /><p>{t('Add a model provider and API key before chatting with Ada.')}</p>{isAdmin ? <Link to="/settings/providers">{t('Set up providers')} →</Link> : null}</div> : null}
        <ErrorBanner message={error} />
        <form className={`co-composer ${dragging ? 'dragging' : ''}`} onSubmit={submit} onDragOver={(event) => { if (event.dataTransfer.types.includes('Files')) { event.preventDefault(); setDragging(true) } }} onDragLeave={() => setDragging(false)} onDrop={drop}>
          <input ref={uploadInput} type="file" multiple hidden aria-label={t('Choose files to attach')} onChange={(event) => { const files = [...(event.currentTarget.files ?? [])]; event.currentTarget.value = ''; void upload(files) }} />
          <input ref={cameraInput} type="file" accept="image/*" capture="environment" hidden aria-label={t('Take a photo')} onChange={(event) => { const files = event.currentTarget.files; choosePhotos(files); event.currentTarget.value = '' }} />
          <input ref={libraryInput} type="file" accept="image/*" multiple hidden aria-label={t('Choose photos')} onChange={(event) => { const files = event.currentTarget.files; choosePhotos(files); event.currentTarget.value = '' }} />
          {dragging ? <div className="co-drop-hint"><Icon name="file" size={16} />{t('Drop photos or files to add them to your message')}</div> : null}
          {photos.length || preparing ? <div className="co-photo-strip" role="group" aria-label={t('Attached photos')}>
            {photos.map((photo) => <div className="co-photo-thumb" key={photo.key}><img src={photo.url} alt={photo.name} /><button type="button" aria-label={t('Remove photo')} title={t('Remove photo')} onClick={() => removePhoto(photo.key)}><Icon name="close" size={11} /></button></div>)}
            {Array.from({ length: preparing }, (_, index) => <div className="co-photo-thumb preparing" key={`preparing-${index}`} role="status" aria-label={t('Preparing photo')}><span className="co-photo-spinner" /></div>)}
          </div> : null}
          {pendingFiles.length ? <ul className="co-file-strip" aria-label={t('Attached files')}>
            {pendingFiles.map((file) => <li key={file.key} className={`co-file-chip ${file.status}`} title={file.error ?? file.name}>
              <span className="co-file-badge" aria-hidden="true">{file.status === 'uploading' ? <span className="co-photo-spinner" /> : file.status === 'error' ? '!' : fileBadge(file.name)}</span>
              <span className="co-file-text"><span className="co-file-name">{file.name}</span><span className="co-file-meta" role={file.status === 'error' ? 'alert' : undefined}>{file.status === 'uploading' ? t('Uploading…') : file.status === 'error' ? (file.file ? t('Upload failed') : file.error) : fileSize(file.bytes)}</span></span>
              {file.status === 'error' && file.file ? <button type="button" className="co-file-retry" onClick={() => retryFile(file.key)} aria-label={t('Try uploading {name} again', { name: file.name })} title={file.error}><Icon name="retry" size={13} /></button> : null}
              <button type="button" className="co-file-remove" onClick={() => removeFile(file.key)} aria-label={t('Remove {name}', { name: file.name })} title={t('Remove from message')}><Icon name="close" size={12} /></button>
            </li>)}
          </ul> : null}
          <textarea ref={input} value={draft} onChange={(event) => setDraft(event.target.value)} onKeyDown={composeKey} onPaste={paste} aria-label={t('Message Ada')} placeholder={t('Ask a question, or describe an outcome…')} rows={1} maxLength={20000} disabled={running} />
          <div className="co-composer-foot"><PopMenu label={t('Add photos or files')} icon="plus" align="left" up className="co-add-menu" items={addMenu} /><span className="co-composer-spacer" />{running ? <button className="co-stop-button" type="button" onClick={() => void stop()} title={t('Stop (Esc)')}><Icon name="stop" size={12} />{t('Stop')}</button> : <button className="co-send-button" type="submit" aria-label={t('Send message')} disabled={sending || preparing > 0 || filesBusy || (!draft.trim() && !photos.length && !sendableFiles) || !hasProvider}><Icon name="arrow" size={18} /></button>}</div>
        </form>
      </div>
    </main>
    {browserOpen ? <BrowserWindow onClose={closeBrowser} closing={browserDone} onKeepOpen={() => setBrowserFor(null)} autoOpen={browserAutoOpen} onAutoOpen={chooseBrowserAutoOpen} full={browserFull} onFull={setBrowserFull} /> : null}
    {showCanvas ? <SidePanel state={canvas} missionIDs={missionIDs} onChange={setCanvas} onClose={() => setCanvas(null)} onResize={resizeCanvas} /> : null}
    {retentionFor ? <RetentionPrompt onClose={() => setRetentionFor(null)} onChosen={(settings) => {
      const chatID = retentionFor
      setArchiveSettings(settings)
      setRetentionFor(null)
      void archiveNow(chatID)
    }} /> : null}
    {archivedOpen ? <ArchivedChats settings={archiveSettings} onSettings={setArchiveSettings} onRestored={restored} onClose={() => setArchivedOpen(false)} onOpen={(chatID) => { setArchivedOpen(false); navigate(`/chats/${chatID}`) }} /> : null}
    {digestOpen && digest ? <DigestModal digest={digest} onChange={setDigest} onStarter={handlers.onStarter} onOpenChat={(chatID) => navigate(`/chats/${chatID}`)} onClose={() => setDigestOpen(false)} /> : null}
    {promptCardsOpen ? <PromptCardsModal cards={promptCards} draft={promptCardsOpen.draft} onChange={setPromptCards} onUse={(text) => { setPromptCardsOpen(null); prompt(text) }} onClose={() => setPromptCardsOpen(null)} /> : null}
    {guide && (!guide.completed || searchParams.get('guide') === '1') ? <Guide onFinish={finishGuide} /> : null}
    {voiceOpen ? <VoiceMode docked={browserOpen} onSend={sendMessage} onTranscribe={transcribeVoice} onClose={() => setVoiceOpen(false)} activity={liveActivity} transcript={conversation && (conversation.messages.length || actions.length) ? (voice) => <ConversationMessages conversation={conversation} busy={sending || running} actions={actions} onActions={setActions} readAloud={false} handlers={{
      ...handlers,
      // In voice mode, replies picked from the chat are sent through voice so Ada answers out loud.
      onRetry: voice.send,
      onQuickReply: voice.send,
      onChoice: voice.choose,
      onStarter: voice.send,
      onEdit: voice.edit,
      onOpenCanvas: (state) => { setVoiceOpen(false); openCanvas(state) },
      onPromptCards: undefined,
    }} /> : null} /> : null}
  </div>
}
