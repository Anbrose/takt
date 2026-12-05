CREATE TABLE "runs" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"project_id" uuid NOT NULL,
	"name" text NOT NULL,
	"finished_at" timestamp with time zone,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
DROP INDEX "tasks_one_root_per_project";--> statement-breakpoint
ALTER TABLE "tasks" ADD COLUMN "run_id" uuid;--> statement-breakpoint
ALTER TABLE "tasks" ADD COLUMN "source_task_id" uuid;--> statement-breakpoint
ALTER TABLE "tasks" ADD COLUMN "skipped_at" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "runs" ADD CONSTRAINT "runs_project_id_projects_id_fk" FOREIGN KEY ("project_id") REFERENCES "public"."projects"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "runs_project_idx" ON "runs" USING btree ("project_id","created_at");--> statement-breakpoint
ALTER TABLE "tasks" ADD CONSTRAINT "tasks_run_id_runs_id_fk" FOREIGN KEY ("run_id") REFERENCES "public"."runs"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "tasks_run_idx" ON "tasks" USING btree ("run_id");--> statement-breakpoint
CREATE UNIQUE INDEX "tasks_one_template_root" ON "tasks" USING btree ("project_id") WHERE "tasks"."parent_id" is null and "tasks"."run_id" is null;--> statement-breakpoint
CREATE UNIQUE INDEX "tasks_one_run_root" ON "tasks" USING btree ("run_id") WHERE "tasks"."parent_id" is null and "tasks"."run_id" is not null;--> statement-breakpoint
delete from watch_items where task_id in (select id from tasks where run_id is null);--> statement-breakpoint
delete from task_watches where task_id in (select id from tasks where run_id is null);--> statement-breakpoint
update tasks set completed_at = null, starts_at = null where run_id is null;--> statement-breakpoint
update prerequisites set done_at = null;
