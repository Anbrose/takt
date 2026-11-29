import { GoogleGenAI } from '@google/genai';
import { z } from 'zod';
import type { VertexOptions } from '../llm/vertex-extractor.ts';
import {
  SUMMARY_PROMPT,
  SummarySchema,
  renderSummaryInput,
  type SummarizeInput,
  type Summarizer,
} from './summarizer.ts';

const TIMEOUT_MS = 15_000;

/** Gemini Flash-Lite on Vertex AI. */
export class VertexSummarizer implements Summarizer {
  private readonly ai: GoogleGenAI;
  constructor(
    private readonly opts: VertexOptions,
    ai?: Pick<GoogleGenAI, 'models'>,
  ) {
    this.ai = (ai as GoogleGenAI | undefined) ?? new GoogleGenAI({ vertexai: true, project: opts.project, location: opts.location });
  }

  async summarize(input: SummarizeInput): Promise<{ index: number; summary: string }[]> {
    if (input.hits.length === 0) return [];
    const res = await this.ai.models.generateContent({
      model: this.opts.model,
      contents: renderSummaryInput(input),
      config: {
        systemInstruction: SUMMARY_PROMPT,
        // A hung call would hold the tick lock; give up and let the next tick retry.
        abortSignal: AbortSignal.timeout(TIMEOUT_MS),
        temperature: 0,
        responseMimeType: 'application/json',
        responseJsonSchema: z.toJSONSchema(SummarySchema, { target: 'draft-7' }),
      },
    });
    const { items } = SummarySchema.parse(JSON.parse(res.text ?? ''));
    const seen = new Set<number>();
    return items.filter((i) => {
      if (i.index >= input.hits.length || seen.has(i.index)) return false;
      seen.add(i.index);
      return true;
    });
  }
}
