// Test -> security scan -> deploy -> smoke test, with automatic rollback on failure.
// Needs on the agent: docker, python3, helm, kubectl, trivy.  Credential: 'k3s-kubeconfig' (secret file).
pipeline {
    agent any
    options { timestamps(); timeout(time: 30, unit: 'MINUTES') }
    environment {
        REGISTRY   = 'localhost:5000'
        KUBECONFIG = credentials('k3s-kubeconfig')
    }

    stages {
        stage('Test') {
            steps {
                sh '''
                  python3 -m venv .venv
                  .venv/bin/pip install -q -r app/requirements.txt -r remediator/requirements.txt pytest flake8 bandit
                  .venv/bin/flake8 --max-line-length 120 app remediator
                  cd remediator && ../.venv/bin/python -m pytest -q --junitxml=../test-results.xml
                '''
                sh 'helm lint helm/jidoka'
            }
            post { always { junit allowEmptyResults: true, testResults: 'test-results.xml' } }
        }

        stage('Build') {
            steps {
                script { env.TAG = "${env.BUILD_NUMBER}-${env.GIT_COMMIT.take(7)}" }
                sh '''
                  docker build -t $REGISTRY/jidoka-app:$TAG app
                  docker build -t $REGISTRY/jidoka-remediator:$TAG remediator
                '''
            }
        }

        stage('Security Scan') {
            steps {
                sh '''
                  .venv/bin/bandit -q -r app remediator -x '*/tests/*' -ll
                  trivy image --exit-code 1 --severity CRITICAL --ignore-unfixed $REGISTRY/jidoka-app:$TAG
                  trivy image --exit-code 1 --severity CRITICAL --ignore-unfixed $REGISTRY/jidoka-remediator:$TAG
                  trivy config --exit-code 1 --severity CRITICAL helm/
                '''
            }
        }

        stage('Deploy') {
            steps {
                script { env.DEPLOYED = 'true' }
                sh '''
                  docker push $REGISTRY/jidoka-app:$TAG
                  docker push $REGISTRY/jidoka-remediator:$TAG
                  helm upgrade --install jidoka helm/jidoka -n jidoka --create-namespace \
                    --set tag=$TAG --atomic --wait --timeout 5m
                '''
            }
        }

        stage('Smoke Test') {
            steps {
                sh '''
                  kubectl -n jidoka rollout status deploy/jidoka-app --timeout=120s
                  kubectl -n jidoka exec deploy/jidoka-app -- python -c \
                    "import urllib.request as u; assert b'$TAG' in u.urlopen('http://jidoka-app/').read()"
                '''
            }
        }
    }

    post {
        // --atomic already undoes a failed install; this also undoes a release that deployed but failed the smoke test
        failure {
            script {
                if (env.DEPLOYED) { sh 'helm rollback jidoka -n jidoka --wait || true' }
            }
        }
    }
}
