declare @i int=0

while @i < 50
begin

    insert [Demo Warehouse Table] (Noise)
    select newID()

    insert [Demo Warehouse Table 2] (Noise)
    select newID()
select @i = @i+1
end