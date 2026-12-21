CREATE TABLE "ProjectTags" (
"ProjectId" integer not null ,
"TagId" integer not null );
CREATE TABLE "Projects" (
"ProjectId" integer primary key autoincrement not null ,
"Name" varchar not null ,
"Icon" varchar ,
"Color" varchar not null ,
"HourlyRate" float not null ,
"Currency" varchar not null ,
"Details" varchar not null ,
"SortIndex" integer not null ,
"Hidden" integer not null ,
"IsLumpSum" integer not null );
CREATE TABLE "Settings" (
"SettingId" varchar primary key not null ,
"Value" varchar );
CREATE TABLE "Tags" (
"TagId" integer primary key autoincrement not null ,
"Value" varchar not null ,
"Type" integer not null ,
"SortIndex" integer not null ,
"AutoAssign" integer not null ,
"Details" varchar not null ,
"Icon" varchar ,
"Color" varchar not null ,
"AdjustmentValue" float not null , Hidden integer NOT NULL DEFAULT 0);
CREATE TABLE "WorkUnitTags" (
"WorkUnitId" integer not null ,
"TagId" integer not null ,
"CustomValue" varchar );
CREATE TABLE "WorkUnits" (
"WorkUnitId" integer primary key autoincrement not null ,
"ProjectId" integer not null ,
"Duration" bigint not null ,
"End" bigint not null ,
"Description" varchar not null ,
"Details" varchar not null ,
"Start" bigint not null );
