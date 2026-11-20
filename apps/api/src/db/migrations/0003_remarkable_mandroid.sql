CREATE TABLE "fx_rates" (
	"base" text NOT NULL,
	"date" date NOT NULL,
	"rates" jsonb NOT NULL,
	"fetched_at" timestamp with time zone NOT NULL,
	CONSTRAINT "fx_rates_base_date_pk" PRIMARY KEY("base","date")
);
