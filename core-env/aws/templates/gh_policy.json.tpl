{
 "Version": "2012-10-17",
 "Statement": [
  { "Effect": "Allow", "Action": "ecr:GetAuthorizationToken", "Resource": "*" },
  {
   "Effect": "Allow",
   "Action": [
    "ecr:BatchCheckLayerAvailability",
    "ecr:BatchGetImage",
    "ecr:CompleteLayerUpload",
    "ecr:GetDownloadUrlForLayer",
    "ecr:InitiateLayerUpload",
    "ecr:PutImage",
    "ecr:UploadLayerPart"
   ],
   "Resource": "arn:aws:ecr:us-west-2:${AWS_ACCOUNT_ID}:repository/sedemo/beyond-k8s-lambda"
  }
 ]
}