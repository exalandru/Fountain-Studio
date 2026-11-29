import { useEffect, useMemo, useRef, useState } from 'react';
import type { InconsistencyState } from '@shared/appdata/index.js';
import type { AiInconsistency, InconsistencyStatus } from '@shared/ai/index.js';
import {
  approximateTokens,
  buildCharacterVoiceContext,
  buildVoiceConsistencyPrompt,
  voiceConsistencySystemPrompt,
  parseInconsistencies,
} from '@shared/ai/index.js';
import type { ParseResponse } from '@shared/analysis/index.js';
import type { Locale, Translator } from '@shared/i18n/index.js';
import { parse } from '@shared/fountain/index.js';
import {
  beginDocumentOperation,
  type DocumentOperationContext,
} from '@shared/documents/operations.js';
import type { AiRequestHandle } from './request.js';
import { startCollectedAiRequest } from './request.js';
import { Button } from '../ui/Button.js';
import { Dialog } from '../ui/Dialog.js';
import { Field } from '../ui/Field.js';
import { Select } from '../ui/Select.js';

interface VoiceConsistencyPanelProps {
  documentId: string;
  documentRevision: number;
  screenplay: string;
  /** `null` until the first analysis lands; the character list comes from it. */
  analysis: ParseResponse | null;
  /** One entry per character, so each voice keeps its own findings. */
  state: Record<string, InconsistencyState>;
  t: Translator['t'];
  locale: Locale;
  onStateChange: (characterName: string, state: InconsistencyState) => void;
  onAnalysisResult: (
    operation: DocumentOperationContext,
    characterName: string,
    state: InconsistencyState,
  ) => boolean;
  onSelectReference: (reference: { sceneNumber: string; heading: string }) => void;
  onClose: () => void;
}

export function VoiceConsistencyPanel({
  documentId,
  documentRevision,
  screenplay,
  analysis,
  state,
  t,
  locale,
  onStateChange,
  onAnalysisResult,
  onSelectReference,
  onClose,
}: VoiceConsistencyPanelProps) {
  const requestRef = useRef<AiRequestHandle | null>(null);
  const latestOperation = useRef<DocumentOperationContext | null>(null);
  const cancelled = useRef(false);
  const [running, setRunning] = useState(false);
  const [phase, setPhase] = useState('');
  const [elapsedSeconds, setElapsedSeconds] = useState(0);
  const [error, setError] = useState<string | null>(null);
  const [selectedCharacter, setSelectedCharacter] = useState<string | null>(null);

  // Speaking characters only, busiest first. `ParseResponse.characters` arrives in order of
  // appearance — `parse.worker.ts` maps the parser's own Map without sorting it, and only
  // `buildCompletionIndex` sorts by frequency, for a different consumer. The order is
  // established here rather than assumed: it is what makes the rail readable, since the
  // voices worth checking are the ones that carry the picture.
  const parsed = useMemo(
    () => (analysis === null ? parse(screenplay) : null),
    [analysis, screenplay],
  );
  const characters = useMemo(
    () =>
      (analysis?.characters ?? [...(parsed?.characters.values() ?? [])])
        .filter((character) => character.speeches > 0)
        .map((character) => ({ name: character.name, speeches: character.speeches }))
        // Ties keep a stable, readable order rather than whichever the parser happened to
        // reach first: a rail with six two-speech parts should not reshuffle between runs.
        .sort((a, b) => b.speeches - a.speeches || a.name.localeCompare(b.name)),
    [analysis, parsed],
  );

  useEffect(
    () => () => {
      cancelled.current = true;
      latestOperation.current = null;
      void requestRef.current?.cancel();
    },
    [],
  );

  useEffect(() => {
    if (!running) return;
    const started = Date.now();
    const timer = window.setInterval(
      () => setElapsedSeconds(Math.floor((Date.now() - started) / 1_000)),
      250,
    );
    return () => window.clearInterval(timer);
  }, [running]);

  const currentItems = useMemo(() => {
    if (!selectedCharacter) return [];
    return state[selectedCharacter]?.items || [];
  }, [selectedCharacter, state]);

  const request = async (profileId: string, prompt: string, label: string): Promise<string> => {
    if (cancelled.current) throw new Error(t('ai.error.cancelled'));
    setPhase(label);
    const handle = startCollectedAiRequest(
      {
        requestId: `voice-${crypto.randomUUID()}`,
        profileId,
        mode: 'factual',
        temperature: 0.2,
        systemPrompt: voiceConsistencySystemPrompt(locale),
        messages: [{ role: 'user', content: prompt }],
      },
      (next) => {
        if (next === 'reasoning') setPhase(t('ai.request.reasoning'));
      },
    );
    requestRef.current = handle;
    return handle.promise;
  };

  const analyse = async () => {
    if (!selectedCharacter || running) return;
    const character = selectedCharacter;

    const operation = beginDocumentOperation(
      { id: documentId, revision: documentRevision },
      'voice',
    );
    latestOperation.current = operation;

    setRunning(true);
    setElapsedSeconds(0);
    setError(null);
    cancelled.current = false;
    try {
      const config = await window.quantum.invoke('ai:config:get', undefined);
      if (latestOperation.current?.requestId !== operation.requestId) return;
      // `AnalyzedScene` holds indexes into the flat element list rather than a nested AST,
      // so the scene's own elements are gathered here.
      const scenes = analysis
        ? analysis.scenes.map((scene) => ({
            number: scene.number,
            heading: scene.heading,
            location: scene.location,
            elements: scene.elementIndexes.flatMap((index) => {
              const element = analysis.elements[index];
              return element ? [element] : [];
            }),
          }))
        : (parsed?.scenes ?? []);
      const context = buildCharacterVoiceContext(scenes, character);

      // Judging a voice means holding all of it at once, so this analysis is deliberately
      // never chunked. The guard is a safety net, at the same threshold as the inconsistency
      // report: no real character speaks anywhere near this much.
      if (approximateTokens(context) > 50_000) {
        throw new Error(t('ai.error.tooLong'));
      }

      const output = await request(
        config.activeProfileId,
        buildVoiceConsistencyPrompt(character, context),
        t('voice.analysing', { character }),
      );

      const items = parseInconsistencies(output);
      if (cancelled.current || latestOperation.current?.requestId !== operation.requestId) return;
      onAnalysisResult(operation, character, { items, analyzedAt: Date.now() });
    } catch (reason) {
      if (!cancelled.current && latestOperation.current?.requestId === operation.requestId) {
        setError(reason instanceof Error ? reason.message : String(reason));
      }
    } finally {
      if (latestOperation.current?.requestId === operation.requestId) {
        requestRef.current = null;
        setRunning(false);
        setPhase('');
      }
    }
  };

  const stop = async () => {
    cancelled.current = true;
    await requestRef.current?.cancel();
    setRunning(false);
    setPhase('');
  };

  const setStatus = (id: string, status: InconsistencyStatus) => {
    if (!selectedCharacter) return;
    const charState = state[selectedCharacter] || { items: [], analyzedAt: 0 };
    onStateChange(selectedCharacter, {
      ...charState,
      items: charState.items.map((item) => (item.id === id ? { ...item, status } : item)),
    });
  };

  return (
    <Dialog
      className="consistency-dialog"
      title={t('voice.title')}
      subtitle={t('voice.subtitle')}
      closeLabel={t('voice.close')}
      onClose={onClose}
    >
      <div className="consistency-pane voice-layout">
        {/*
         * The character choice is a rail, not a chooser.
         *
         * A screenplay has ten to thirty speaking parts, and a chooser shows one of them at a
         * time. Three things a writer needs before picking are already known here and were
         * being thrown away: which voices exist, which have been analysed already — `state`
         * is keyed by character, so that was always readable — and who carries the picture,
         * which is the order the list is already in.
         */}
        <nav className="rail voice-rail">
          <p className="rail-heading">{t('voice.characters')}</p>
          <ul className="rail-list" aria-label={t('voice.selectCharacter')}>
            {characters.map((character) => {
              const analysed = Boolean(state[character.name]?.analyzedAt);
              const current = character.name === selectedCharacter;
              return (
                <li key={character.name}>
                  <button
                    type="button"
                    className={`rail-row voice-row${current ? ' is-current' : ''}`}
                    aria-current={current ? 'true' : undefined}
                    disabled={running}
                    onClick={() => setSelectedCharacter(character.name)}
                  >
                    {/* The dot states a fact the panel already held and never showed: this
                        voice has a report waiting. Never colour alone — it carries a title
                        as well, because a dot is not readable. */}
                    <span
                      className={`voice-analysed${analysed ? ' is-analysed' : ''}`}
                      title={analysed ? t('voice.analysed') : t('voice.notAnalysedShort')}
                    >
                      <span className="sr-only">
                        {analysed ? t('voice.analysed') : t('voice.notAnalysedShort')}
                      </span>
                    </span>
                    <span className="rail-identity">
                      <span className="rail-name">{character.name}</span>
                    </span>
                    {/*
                     * The bare count, in a tag. The unit is carried by the accessible name
                     * rather than drawn twenty-five times down a narrow column — the mockup
                     * shows "18", not "18 speeches", and on a full cast the word is noise.
                     */}
                    <span
                      className="voice-speeches"
                      aria-label={t('voice.speeches', { count: character.speeches })}
                    >
                      {character.speeches}
                    </span>
                  </button>
                </li>
              );
            })}
          </ul>
        </nav>

        <div className="voice-body">
          <div className="voice-controls">
            {selectedCharacter && !running && (
              <Button variant="primary" onClick={() => void analyse()}>
                {t('voice.analyse')}
              </Button>
            )}

            {running && (
              <div className="consistency-running" role="status">
                <div className="consistency-orbit" aria-hidden="true">
                  <span />
                  <span />
                  <span />
                </div>
                <div>
                  <strong>{phase || t('ai.request.reasoning')}</strong>
                  <small>
                    {t('consistency.elapsed', {
                      minutes: Math.floor(elapsedSeconds / 60),
                      seconds: String(elapsedSeconds % 60).padStart(2, '0'),
                    })}
                  </small>
                </div>
                <Button onClick={() => void stop()}>{t('ai.request.stop')}</Button>
              </div>
            )}
            {error ? (
              <p className="ai-warning" role="alert">
                {error}
              </p>
            ) : null}
          </div>

          <div className="consistency-results">
            {!selectedCharacter ? (
              <div className="panel-placeholder">{t('voice.selectFirst')}</div>
            ) : currentItems.length === 0 ? (
              <div className="panel-placeholder">
                {state[selectedCharacter]?.analyzedAt
                  ? t('consistency.empty')
                  : t('voice.notAnalysed')}
              </div>
            ) : (
              currentItems.map((item: AiInconsistency) => (
                <article key={item.id} className={`consistency-item severity-${item.severity}`}>
                  <div className="consistency-item-heading">
                    <strong>{t('consistency.type.voice')}</strong>
                    <span>{t(`consistency.severity.${item.severity}`)}</span>
                  </div>
                  <p>{item.description}</p>
                  {item.references.map((reference, index) => (
                    <button
                      type="button"
                      className="consistency-reference"
                      key={`${reference.sceneNumber}-${index}`}
                      onClick={() => onSelectReference(reference)}
                    >
                      {reference.sceneNumber} · {reference.heading}
                      <small>{reference.quote}</small>
                    </button>
                  ))}
                  {item.suggestion ? (
                    <p className="consistency-suggestion">{item.suggestion}</p>
                  ) : null}
                  <Field label={t('consistency.statusLabel')} labelHidden>
                    <Select
                      scale="compact"
                      value={item.status}
                      onChange={(next) => setStatus(item.id, next as InconsistencyStatus)}
                    >
                      <option value="open">{t('consistency.status.open')}</option>
                      <option value="ignored">{t('consistency.status.ignored')}</option>
                      <option value="resolved">{t('consistency.status.resolved')}</option>
                    </Select>
                  </Field>
                </article>
              ))
            )}
          </div>
        </div>
      </div>
    </Dialog>
  );
}
