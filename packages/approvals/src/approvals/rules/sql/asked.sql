select approvers
from approvals.request
where request_id = $1;
