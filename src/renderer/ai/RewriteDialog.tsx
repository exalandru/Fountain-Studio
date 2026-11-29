import { useEffect, useRef, useState } from 'react';
import type { RewriteState } from '@shared/appdata/index.js';
import type { RewriteTone } from '@shared/ai/index.js';
import {
  acceptRewriteVariants,
  buildRewritePrompt,
  buildSynonymPrompt,
  parseShortSuggestions,
  REWRITE_SYSTEM_PROMPT,
  SYNONYM_SYSTEM_PROMPT,
} from '@shared/ai/index.js';
import { useTranslator } from '../hooks/useTranslator.js';
import {
  beginDocumentOperation,
  type DocumentOperationContext,
} from '@shared/documents/operations.js';
import type { AiRequestHandle } from './request.js';
import { startCollectedAiRequest } from './request.js';
import { Button } from '../ui/Button.js';
import { Field } from '../ui/Field.js';
import { Select } from '../ui/Select.js';
import { TextInput } from '../ui/TextInput.js';
import { ToolPopover } from '../ui/ToolPopover.js';
import { useToolPopoverPin } from '../ui/useToolPopoverPin.js';

export interface RewriteSelection {
  operation: DocumentOperationContext;
  from: number;
  to: number;
  text: string;
  elementKind: string;
  speaker: string | null;
  sceneHeading: string | null;
  sceneContext: string;
  /**
   * What surrounds the selection on its own line, so the popover can show the phrase in
   * context (I3) without depending on the editor still being visible behind it.
   */
  lineContext: { before: string; after: string };
  anchor: { x: number; y: number } | null;
  initialTool?: 'rewrite' | 'synonyms';
}

interface RewriteDialogProps {
  selection: RewriteSelection;
  state: RewriteState;
  onStateChange: (state: RewriteState) => void;
  onReplace: (selection: RewriteSelection, content: string) => boolean;
  onClose: () => void;
}

const TONES: RewriteTone[] = [
  'neutral',
  'concise',
  'cinematic',
  'dramatic',
  'comic',
  'formal',
  'colloquial',
  'custom',
];

const REWRITE_REPAIR_INSTRUCTION = `Your previous reply was not valid for this task.
Return only a JSON object {"variants":["...","...","..."]} with exactly three distinct rewrites of the selected text alone.
Do not invent scene headings, character cues, dialogue blocks, transitions, camera directions, or Fountain/Markdown emphasis absent from the selection.
No Markdown fences and no commentary.`;

const SYNONYM_REPAIR_INSTRUCTION = `Your previous reply was not valid for this task.
Return only a JSON object {"suggestions":["..."]} with at most ten synonym words or short phrases and no commentary.
No Markdown fences.`;

/*
 * The source strip is one line tall and scrolls to three at most, so the surrounding line
 * is cut rather than wrapped. The ellipsis marks the cut so nobody reads the strip as the
 * whole sentence.
 */
const CONTEXT_CHARACTERS = 90;

function trimTail(before: string): string {
  return before.length <= CONTEXT_CHARACTERS
    ? before
    : `…${before.slice(before.length - CONTEXT_CHARACTERS)}`;
}

function trimHead(after: string): string {
  return after.length <= CONTEXT_CHARACTERS ? after : `${after.slice(0, CONTEXT_CHARACTERS)}…`;
}

export function RewriteDialog({
  selection,
  state,
  onStateChange,
  onReplace,
  onClose,
}: RewriteDialogProps) {
  const { t } = useTranslator();
  const requestRef = useRef<AiRequestHandle | null>(null);
  const latestOperation = useRef<DocumentOperationContext | null>(null);
  const tool = selection.initialTool ?? 'rewrite';
  const [pinned, setPinned] = useToolPopoverPin(tool);
  const [variants, setVariants] = useState<string[]>([]);
  const [phase, setPhase] = useState<'idle' | 'waiting' | 'reasoning' | 'answering'>('idle');
  const [error, setError] = useState<string | null>(null);

  // Cancel any pending AI request on unmount.
  useEffect(
    () => () => {
      latestOperation.current = null;
      void requestRef.current?.cancel();
    },
    [],
  );

  const generate = async () => {
    await requestRef.current?.cancel();
    const operation = beginDocumentOperation(
      {
        id: selection.operation.documentId,
        revision: selection.operation.documentRevision,
      },
      'rewrite',
    );
    latestOperation.current = operation;
    setVariants([]);
    setError(null);
    setPhase('waiting');

    const isCurrent = () => latestOperation.current?.requestId === operation.requestId;

    const primaryUserContent =
      tool === 'synonyms'
        ? buildSynonymPrompt(selection.text, selection.sceneContext)
        : buildRewritePrompt({
            selection: selection.text,
            elementKind: selection.elementKind,
            speaker: selection.speaker,
            tone: state.lastTone,
            customStyle: state.customStyle,
          });

    const accept = (output: string): string[] | null => {
      if (tool === 'synonyms') {
        const parsed = parseShortSuggestions(output);
        return parsed.length > 0 ? parsed : null;
      }
      const accepted = acceptRewriteVariants(output, selection.text);
      return accepted.ok ? accepted.variants : null;
    };

    try {
      const config = await window.quantum.invoke('ai:config:get', undefined);
      if (!isCurrent()) return;

      const runOnce = async (messages: Array<{ role: 'user' | 'assistant'; content: string }>) => {
        const request = startCollectedAiRequest(
          {
            requestId: operation.requestId,
            profileId: config.activeProfileId,
            mode: 'creative',
            temperature: tool === 'synonyms' ? 0.7 : 0.8,
            reasoning: 'disabled',
            systemPrompt: tool === 'synonyms' ? SYNONYM_SYSTEM_PROMPT : REWRITE_SYSTEM_PROMPT,
            messages,
          },
          setPhase,
        );
        requestRef.current = request;
        return request.promise;
      };

      let output = await runOnce([{ role: 'user', content: primaryUserContent }]);
      if (!isCurrent()) return;

      let parsed = accept(output);
      if (!parsed) {
        // One bounded repair attempt for malformed / contract-invalid model output.
        // Gate before starting: regenerate/unmount must not orphan a second network call.
        if (!isCurrent()) return;
        output = await runOnce([
          { role: 'user', content: primaryUserContent },
          { role: 'assistant', content: output.slice(0, 4_000) },
          {
            role: 'user',
            content: tool === 'synonyms' ? SYNONYM_REPAIR_INSTRUCTION : REWRITE_REPAIR_INSTRUCTION,
          },
        ]);
        if (!isCurrent()) return;
        parsed = accept(output);
      }

      if (!parsed) throw new Error(t('rewrite.invalidResponse'));
      setVariants(parsed);
      setPhase('idle');
    } catch (reason) {
      if (!isCurrent()) return;
      setError(reason instanceof Error ? reason.message : String(reason));
      setPhase('idle');
    }
  };

  useEffect(() => {
    const timer = window.setTimeout(() => void generate(), 0);
    return () => window.clearTimeout(timer);
    // The first generation belongs to the selection that opened this popover.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const busy = phase !== 'idle';
  const title = t(tool === 'synonyms' ? 'rewrite.synonymsTitle' : 'rewrite.title');
  // Synonyms are ten short words, so they read as chips. Rewrites are three sentences and
  // read as numbered rows. The class the E2E suite counts rides on the button either way.
  const chips = tool === 'synonyms';

  const variantButtons = variants.map((variant, index) => (
    <button
      key={`${index}-${variant}`}
      type="button"
      className="rewrite-variant"
      onClick={() => {
        if (onReplace(selection, variant)) onClose();
      }}
    >
      {chips ? null : <span>{index + 1}</span>}
      <p>{variant}</p>
    </button>
  ));

  return (
    <ToolPopover
      className="rewrite-popover"
      tool={tool}
      title={title}
      closeLabel={t('rewrite.close')}
      moveLabel={t('toolPopover.move')}
      pinLabel={t('toolPopover.pin')}
      anchor={selection.anchor}
      pinned={pinned}
      onPinnedChange={setPinned}
      source={
        <>
          {trimTail(selection.lineContext.before)}
          <b>{selection.text}</b>
          {trimHead(selection.lineContext.after)}
        </>
      }
      footer={
        <span className="tool-popover-hint">
          {t(chips ? 'rewrite.synonymsHint' : 'rewrite.hint')} · <kbd>Esc</kbd>{' '}
          {t('toolPopover.closes')}
        </span>
      }
      onClose={onClose}
    >
      <div className="rewrite-controls">
        {tool === 'rewrite' ? (
          <Field label={t('rewrite.tone')}>
            <Select
              value={state.lastTone}
              onChange={(next) => onStateChange({ ...state, lastTone: next as RewriteTone })}
            >
              {TONES.map((tone) => (
                <option key={tone} value={tone}>
                  {t(`rewrite.tone.${tone}`)}
                </option>
              ))}
            </Select>
          </Field>
        ) : null}
        {tool === 'rewrite' && state.lastTone === 'custom' ? (
          <TextInput
            value={state.customStyle}
            maxLength={500}
            aria-label={t('rewrite.customPlaceholder')}
            placeholder={t('rewrite.customPlaceholder')}
            onChange={(event) => onStateChange({ ...state, customStyle: event.target.value })}
          />
        ) : null}
        <Button disabled={busy} onClick={() => void generate()}>
          {t('rewrite.regenerate')}
        </Button>
      </div>
      <div className={chips ? 'rewrite-chips' : 'rewrite-results'}>
        {busy ? (
          <div className="rewrite-loading">
            <span className="ai-thinking-dot" />
            {phase === 'reasoning' ? t('ai.request.reasoning') : t('rewrite.generating')}
          </div>
        ) : null}
        {error ? (
          <p className="ai-warning" role="alert">
            {error}
          </p>
        ) : null}
        {variantButtons}
      </div>
    </ToolPopover>
  );
}
