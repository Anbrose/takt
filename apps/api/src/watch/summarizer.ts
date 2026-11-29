import { z } from 'zod';
import type { SearchHit } from './search.ts';

export interface SummarizeInput {
  task: { name: string; place: string; startsAtLocal: string };
  hits: (SearchHit & { keyword: string })[];
}

export interface Summarizer {
  /** `index` points into `input.hits`; hits left out are irrelevant. */
  summarize(input: SummarizeInput): Promise<{ index: number; summary: string }[]>;
}

export const SummarySchema = z.object({
  items: z.array(z.object({ index: z.int().min(0), summary: z.string() })),
});

export const SUMMARY_PROMPT = `你是出行任务的资讯整理助手。输入是任务信息和一组编号的搜索结果（从 0 开始）。
规则：
- 每条相关结果用一句话概括，不超过 60 字。
- 只陈述事实，不给建议，不评价是否适合出行。
- 与任务的地点、时间或关键词无关的结果直接丢弃，不要输出。
- 输出 JSON：{ "items": [{ "index": 编号, "summary": "一句话" }] }。`;

export function renderSummaryInput({ task, hits }: SummarizeInput): string {
  const list = hits
    .map((h, i) => `${i}. [${h.keyword}] ${h.title} (${h.source}, ${h.publishedAt ?? '日期不明'})\n${h.snippet}`)
    .join('\n\n');
  return `任务：${task.name}\n地点：${task.place}\n开始时间：${task.startsAtLocal}\n\n搜索结果：\n${list}`;
}

export class FakeSummarizer implements Summarizer {
  readonly calls: SummarizeInput[] = [];
  /** Default: keep every hit, summarising with its title. */
  constructor(private result: { index: number; summary: string }[] | Error | null = null) {}
  async summarize(input: SummarizeInput) {
    this.calls.push(input);
    if (this.result instanceof Error) throw this.result;
    return this.result ?? input.hits.map((h, index) => ({ index, summary: h.title }));
  }
}
