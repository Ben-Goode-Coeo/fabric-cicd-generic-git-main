select 
    *
from [Demo Warehouse Table] t1
full join [Demo Warehouse Table 2] t2 on t1.ID = t2.ID or t1.Noise = t2.Noise