CREATE TABLE [dbo].[Demo Warehouse Table] (
    [ID]    BIGINT       IDENTITY NOT NULL,
    [Noise] VARCHAR (50) NOT NULL
);


GO

ALTER TABLE [dbo].[Demo Warehouse Table]
    ADD PRIMARY KEY NONCLUSTERED ([ID] ASC) NOT ENFORCED;


GO