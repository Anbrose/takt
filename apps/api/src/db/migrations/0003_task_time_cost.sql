CREATE TABLE "fx_rates" (
	"base" text NOT NULL,
	"date" date NOT NULL,
	"rates" jsonb NOT NULL,
	"fetched_at" timestamp with time zone NOT NULL,
	CONSTRAINT "fx_rates_base_date_pk" PRIMARY KEY("base","date")
);
--> statement-breakpoint
ALTER TABLE "projects" ADD COLUMN "currency" text DEFAULT 'CNY' NOT NULL;--> statement-breakpoint
ALTER TABLE "projects" ADD COLUMN "time_zone" text DEFAULT 'Asia/Shanghai' NOT NULL;--> statement-breakpoint
ALTER TABLE "tasks" ADD COLUMN "duration_minutes" integer;--> statement-breakpoint
ALTER TABLE "tasks" ADD COLUMN "cost_amount" numeric(14, 2);--> statement-breakpoint
ALTER TABLE "tasks" ADD COLUMN "cost_currency" text;--> statement-breakpoint
ALTER TABLE "tasks" ADD COLUMN "starts_at" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "tasks" ADD CONSTRAINT "tasks_duration_nonneg" CHECK ("tasks"."duration_minutes" is null or "tasks"."duration_minutes" >= 0);--> statement-breakpoint
ALTER TABLE "tasks" ADD CONSTRAINT "tasks_cost_valid" CHECK (("tasks"."cost_amount" is null) = ("tasks"."cost_currency" is null) and ("tasks"."cost_amount" is null or ("tasks"."cost_amount" >= 0 and "tasks"."cost_currency" ~ '^[A-Z]{3}$')));